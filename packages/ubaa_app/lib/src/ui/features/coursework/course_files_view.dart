import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/theme.dart';
import '../../common/error_card.dart' show uiErrorDetailsAction;
import '../../common/state_panel.dart' show UiInlineRetry, UiStatePanel;
import '../../shared/dialogs/sheet.dart' show showUiSheet, UiSheetBody;
import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../shared/file_list/file_tile.dart';
import '../../shared/file_list/selection_bar.dart';
import '../../shared/layout/sub_page_scaffold.dart';
import '../../shared/loading.dart' show LoadingPlaceholder;
import '../../shared/refresh.dart' show PullToRefresh;
import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import '../../shared/text.dart' show uiNonBlank;
import '../../shared/transfer_progress.dart'
    show BhpanProgressTile, TransferProgressTracker;
import 'spoc_files_access.dart';

class CourseFilesView extends StatefulWidget {
  const CourseFilesView({
    super.key,
    required this.access,
    this.courseId,
    this.courseName,
    this.embedded = false,
    this.initialItems,
  });
  final SpocFilesAccess access;
  final String? courseId, courseName;

  /// 嵌在课程主页的页签里：不带自己的标题栏和课程名，只保留文件夹路径。
  final bool embedded;

  /// 已经预读到的根目录（课程主页判断哪个课程有文件时读过），避免重复请求。
  final List<SpocCourseFile>? initialItems;

  @override
  State<CourseFilesView> createState() => _CourseFilesViewState();
}

class _CourseFilesViewState extends State<CourseFilesView> {
  List<SpocCourse> _courses = const [];
  String? _courseId, _courseName;
  var _path = <({String id, String name})>[];
  List<SpocCourseFile>? _items;
  Object? _error;
  var _loading = false;
  var _pulling = false;
  var _coursesLoading = false;
  String? _downloadingId;
  Set<String>? _selection;
  bool _zipping = false;
  final _transfer = TransferProgressTracker();
  int _generation = 0;

  @override
  void dispose() {
    _transfer.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _courseId = widget.courseId;
    _courseName = widget.courseName;
    if (_courseId == null) {
      _loadCourses();
    } else if (widget.initialItems case final items?) {
      _items = items;
    } else {
      _loadFiles();
    }
  }

  bool _current(int generation) => mounted && generation == _generation;

  Future<void> _loadCourses() async {
    final service = widget.access.service;
    if (service == null) return;
    final generation = ++_generation;
    setState(() {
      _coursesLoading = true;
      _error = null;
    });
    try {
      final read = await service.courses();
      if (!_current(generation)) return;
      setState(() {
        _courses = read.data;
        _coursesLoading = false;
      });
      if (_courses.length == 1) {
        _selectCourse(_courses.single.courseId, _courses.single.name);
      }
    } on Object catch (error) {
      if (!_current(generation)) return;
      setState(() {
        _coursesLoading = false;
        _error = error;
      });
    }
  }

  void _selectCourse(String courseId, String name) {
    if (_courseId == courseId && _path.isEmpty && _items != null) return;
    setState(() {
      _courseId = courseId;
      _courseName = name;
      _path = [];
      _items = null;
    });
    _loadFiles();
  }

  Future<void> _loadFiles({bool preserveItems = false}) async {
    final service = widget.access.service;
    final courseId = _courseId;
    if (service == null || courseId == null) return;
    final generation = ++_generation;
    final keepExisting = preserveItems && _items != null;
    setState(() {
      if (!keepExisting) _selection = null;
      _loading = true;
      _error = null;
    });
    try {
      final read = await service.courseFiles(
        courseId,
        folderId: _path.isEmpty ? null : _path.last.id,
      );
      if (!_current(generation)) return;
      setState(() {
        _items = read.data;
        if (keepExisting) _selection = null;
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!_current(generation)) return;
      setState(() {
        _loading = false;
        if (!keepExisting) _items = null;
        _error = error;
      });
    }
  }

  Future<void> _handleRefresh() async {
    if (_zipping) return;
    _pulling = true;
    try {
      await (_courseId == null
          ? _loadCourses()
          : _loadFiles(preserveItems: true));
    } finally {
      _pulling = false;
    }
  }

  void _enter(SpocCourseFile folder) {
    setState(() {
      _path = [..._path, (id: folder.id, name: folder.name)];
      _items = null;
    });
    _loadFiles();
  }

  void _upTo(int depth) {
    if (depth == _path.length) return;
    setState(() {
      _path = _path.sublist(0, depth);
      _items = null;
    });
    _loadFiles();
  }

  void _toggle(SpocCourseFile item) {
    setState(() {
      final selected = _selection ??= <String>{};
      if (!selected.add(item.id)) selected.remove(item.id);
    });
  }

  Future<void> _downloadZip(List<SpocCourseFile> items) async {
    final download = widget.access.downloadCourseZip;
    if (download == null || _zipping || items.isEmpty) return;
    final generation = _generation;
    final route = ModalRoute.of(context);
    bool current() =>
        _current(generation) &&
        !_transfer.cancelled &&
        route?.isActive != false;
    _transfer.reset(cancelTask: false);
    setState(() => _zipping = true);
    try {
      final receipt = await download(items, current, (task) {
        if (!current()) {
          task?.cancel();
          return;
        }
        if (task == null) {
          final prev = _transfer.progress;
          final active = _transfer.task;
          _transfer.complete(
            BhpanTransferProgress(
              phase: BhpanTransferPhase.finalizing,
              bytes: prev?.bytes ?? 0,
              total: prev?.total ?? 0,
            ),
          );
          if (active != null) _transfer.finish(active);
        } else {
          _transfer.start(task, label: '课程文件.zip', upload: false);
        }
      });
      if (!current() || receipt == null) return;
      setState(() => _selection = null);
      _saved(receipt);
    } on Object catch (error) {
      if (!mounted || !current()) return;
      final uiError = error is UiError ? error : null;
      final details = uiErrorDetailsAction(context, uiError);
      showUiSheet<void>(
        context,
        builder: (_) => UiSheetBody(
          title: '课件压缩包未能保存',
          subtitle: uiError?.message ?? '请检查网络或保存位置后重试',
          actions: [
            if (details != null)
              OutlinedButton.icon(
                onPressed: details,
                icon: const Icon(Icons.info_outline, size: 18),
                label: const Text('错误详情'),
              ),
          ],
          children: [
            Text('本次选择了 ${items.length} 项，可调整选择后重试。'),
            for (final item in items) Text(item.name),
          ],
        ),
      );
    } finally {
      if (mounted) {
        _transfer.reset(cancelTask: false);
        setState(() => _zipping = false);
      }
    }
  }

  void _saved(SpocDownloadReceipt receipt) => UbaaFeedback.show(
    context,
    '已保存 ${receipt.fileName}（${formatByteSize(receipt.byteLen)}）',
    kind: UbaaFeedbackKind.success,
  );

  Future<void> _download(SpocCourseFile file) async {
    final download = widget.access.downloadCourseFile;
    if (download == null || _downloadingId != null) return;
    setState(() => _downloadingId = file.id);
    try {
      final route = ModalRoute.of(context);
      final generation = _generation;
      final receipt = await download(
        file,
        () => _current(generation) && route?.isActive != false,
      );
      if (!mounted) return;
      if (receipt != null) _saved(receipt);
    } on Object catch (error) {
      if (!mounted) return;
      UbaaFeedback.showError(
        context,
        error is UiError ? error.message : '下载失败，请稍后重试',
        error,
      );
    } finally {
      if (mounted) setState(() => _downloadingId = null);
    }
  }

  Future<void> _pickCourse() async {
    if (_courses.isEmpty) {
      if (!_coursesLoading) await _loadCourses();
      return;
    }
    final picked = await showUiSheet<_CourseChoice>(
      context,
      builder: (_) => UiSheetBody(
        title: '选择课程',
        children: [
          for (final course in _courses)
            _CourseRow(
              course: course,
              selected: course.courseId == _courseId,
              onTap: () => Navigator.of(
                context,
              ).pop(_CourseChoice(course.courseId, course.name)),
            ),
        ],
      ),
    );
    if (picked != null && mounted) _selectCourse(picked.id, picked.name);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isTouch = uiIsTouchPlatform(context);
    final showEmbeddedRefresh =
        widget.embedded &&
        !isTouch &&
        widget.access.service != null &&
        _courseId != null;
    final hasHeader = widget.embedded
        ? _path.isNotEmpty
        : (_courses.isNotEmpty || _courseId != null);
    final items = _items ?? const <SpocCourseFile>[];
    final showFiles =
        !_coursesLoading &&
        (!_loading || _pulling || items.isNotEmpty) &&
        _courseId != null &&
        items.isNotEmpty;
    final list = showFiles
        ? _fileListView(
            theme,
            colors,
            items,
            hasHeader: hasHeader,
            showEmbeddedRefresh: showEmbeddedRefresh,
          )
        : _statusListView(
            theme,
            colors,
            hasHeader: hasHeader,
            showEmbeddedRefresh: showEmbeddedRefresh,
          );
    final body = PullToRefresh(
      enabled: !_zipping,
      onRefresh: _handleRefresh,
      child: Column(
        children: [
          Expanded(child: list),
          if (_zipping)
            _zipProgress()
          else if (_selection case final selected?)
            _selectionBar(items, selected),
        ],
      ),
    );
    final content = widget.embedded
        ? body
        : UiSubPageScaffold(
            appBar: AppBar(
              // 与应用内其它下钻页保持一致：同一枚返回箭头、同样的标题间距。
              leading: IconButton(
                tooltip: '返回',
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.arrow_back),
              ),
              titleSpacing: 4,
              title: const Text('课程文件'),
              actions: [
                if (!isTouch)
                  IconButton(
                    tooltip: '刷新',
                    onPressed: _loading || _coursesLoading || _zipping
                        ? null
                        : () => _courseId == null
                              ? _loadCourses()
                              : _loadFiles(preserveItems: true),
                    icon: const Icon(Icons.refresh),
                  ),
              ],
            ),
            body: body,
          );
    return PopScope(
      canPop:
          !TickerMode.valuesOf(context).enabled ||
          (_selection == null && _path.isEmpty),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selection != null) {
          setState(() => _selection = null);
        } else if (_path.isNotEmpty && !_zipping) {
          _upTo(_path.length - 1);
        }
      },
      child: content,
    );
  }

  Widget _selectionBar(List<SpocCourseFile> items, Set<String> selected) {
    final available = items.where((item) => item.batchDownloadAllowed);
    final all = available.every((item) => selected.contains(item.id));
    return UiSelectionBar(
      count: selected.length,
      allSelected: all,
      onClear: () => setState(() => _selection = null),
      onToggleAll: () => setState(() {
        _selection = all ? <String>{} : {for (final item in available) item.id};
      }),
      actions: [
        UiSelectionAction(
          label: '下载 ZIP',
          icon: Icons.folder_zip_outlined,
          onPressed: selected.isEmpty
              ? null
              : () => _downloadZip([
                  for (final item in available)
                    if (selected.contains(item.id)) item,
                ]),
        ),
      ],
    );
  }

  Widget _zipProgress() => SafeArea(
    top: false,
    child: ListenableBuilder(
      listenable: _transfer,
      builder: (context, _) => BhpanProgressTile(
        label: _transfer.pollFailed ? '课程文件.zip · 进度暂不可用' : '课程文件.zip',
        upload: false,
        progress:
            _transfer.progress ??
            const BhpanTransferProgress(
              phase: BhpanTransferPhase.queued,
              bytes: 0,
              total: 0,
            ),
        onCancel: _transfer.task == null || _transfer.cancelled
            ? null
            : _transfer.cancel,
      ),
    ),
  );

  Widget _header(ThemeData theme, ColorScheme colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_courses.length > 1 || _courseName == null)
          InkWell(
            borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
            onTap: _coursesLoading || _zipping ? null : _pickCourse,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      uiNonBlank(_courseName) ?? '选择课程',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  Icon(Icons.unfold_more, size: 20, color: colors.primary),
                ],
              ),
            ),
          )
        else
          Text(
            uiNonBlank(_courseName) ?? '课程',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w500,
            ),
          ),
        const SizedBox(height: 4),
        _crumbs(theme, colors),
      ],
    );
  }

  Widget _crumbs(ThemeData theme, ColorScheme colors) {
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    return Wrap(
      spacing: 4,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _crumb('全部文件', 0, muted),
        for (var i = 0; i < _path.length; i++) ...[
          Text('›', style: muted),
          _crumb(_path[i].name, i + 1, muted, current: i == _path.length - 1),
        ],
      ],
    );
  }

  Widget _crumb(
    String label,
    int depth,
    TextStyle? style, {
    bool current = false,
  }) {
    final isCurrent = current || depth == _path.length;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: isCurrent || _zipping ? null : () => _upTo(depth),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 36, minWidth: 36),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Align(
            widthFactor: 1,
            alignment: Alignment.center,
            child: Text(
              label,
              style: style?.copyWith(
                color: isCurrent ? null : Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _embeddedRefreshButton() => IconButton(
    tooltip: '刷新',
    visualDensity: VisualDensity.compact,
    onPressed: _loading || _zipping
        ? null
        : () => _loadFiles(preserveItems: true),
    icon: const Icon(Icons.refresh, size: 20),
  );

  Widget _errorPanel() => UiStatePanel(
    icon: Icons.cloud_off,
    title: '课程文件读取失败',
    detail: _error is UiError ? (_error as UiError).message : '请稍后重试',
    error: _error is UiError ? _error as UiError : null,
    action: '重试',
    onAction: () => _courseId == null ? _loadCourses() : _loadFiles(),
  );

  Widget _topSection(ThemeData theme, ColorScheme colors) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: widget.embedded ? _crumbs(theme, colors) : _header(theme, colors),
  );

  Widget _statusListView(
    ThemeData theme,
    ColorScheme colors, {
    required bool hasHeader,
    required bool showEmbeddedRefresh,
  }) => ListView(
    key: const ValueKey('spoc-course-files'),
    padding: UbaaTheme.pageInsets(
      context,
      top: widget.embedded ? 12 : 8,
      bottom: 24,
    ),
    children: [
      if (hasHeader || showEmbeddedRefresh)
        Row(
          children: [
            Expanded(
              child: hasHeader
                  ? _topSection(theme, colors)
                  : const SizedBox.shrink(),
            ),
            if (showEmbeddedRefresh) _embeddedRefreshButton(),
          ],
        ),
      if (_coursesLoading || _loading)
        const LoadingPlaceholder(compact: true)
      else if (_error != null)
        _errorPanel()
      else if (_courseId == null)
        UiStatePanel(
          icon: Icons.folder_open,
          title: '暂无课程',
          detail: '本学期还没有可浏览的课程文件',
          action: '重新加载',
          onAction: _loadCourses,
        )
      else
        const UiStatePanel(
          icon: Icons.folder_open,
          title: '这里还没有文件',
          detail: '老师上传课件后会显示在这里',
        ),
    ],
  );

  Widget _fileListView(
    ThemeData theme,
    ColorScheme colors,
    List<SpocCourseFile> items, {
    required bool hasHeader,
    required bool showEmbeddedRefresh,
  }) {
    final canSelect =
        widget.access.downloadCourseZip != null &&
        items.any((item) => item.batchDownloadAllowed);
    final hasToolbar = hasHeader || canSelect || showEmbeddedRefresh;
    final offset = hasToolbar || _error != null ? 1 : 0;
    return ListView.builder(
      key: const ValueKey('spoc-course-files'),
      padding: UbaaTheme.pageInsets(
        context,
        top: widget.embedded ? 12 : 8,
        bottom: 24,
      ),
      itemCount: offset + items.length,
      itemBuilder: (context, index) {
        if (offset == 1 && index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hasToolbar)
                Row(
                  children: [
                    Expanded(
                      child: hasHeader
                          ? _topSection(theme, colors)
                          : const SizedBox.shrink(),
                    ),
                    if (showEmbeddedRefresh) _embeddedRefreshButton(),
                    if (canSelect && _selection == null)
                      TextButton.icon(
                        onPressed: _loading || _downloadingId != null
                            ? null
                            : () => setState(() => _selection = {}),
                        icon: const Icon(Icons.checklist),
                        label: const Text('多选'),
                      ),
                  ],
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: UiInlineRetry(
                    message: _error is UiError
                        ? (_error as UiError).message
                        : '刷新失败，请稍后重试',
                    error: _error is UiError ? _error as UiError : null,
                    onRetry: _loading || _zipping
                        ? null
                        : () => _loadFiles(preserveItems: true),
                  ),
                ),
            ],
          );
        }
        final i = index - offset;
        final first = i == 0;
        final last = i == items.length - 1;
        return DecoratedBox(
          decoration: UbaaTheme.groupedRowDecoration(
            colors,
            first: first,
            last: last,
          ),
          child: ClipRRect(
            borderRadius: UbaaTheme.groupedRowRadius(first: first, last: last),
            child: _fileRow(items[i]),
          ),
        );
      },
    );
  }

  Widget _fileRow(SpocCourseFile file) {
    final selecting = _selection != null;
    final canSelect =
        widget.access.downloadCourseZip != null && file.batchDownloadAllowed;
    final canDownload =
        !file.isFolder &&
        file.downloadAllowed &&
        widget.access.downloadCourseFile != null;
    final idle = !_loading && !_zipping && _downloadingId == null;
    return UiFileTile(
      name: file.name,
      nameLines: 2,
      checkboxLabel: '选择 ${file.name}',
      leading: UiFileTypeIcon(name: file.name, isFolder: file.isFolder),
      meta: [
        if (!file.downloadAllowed)
          '老师限制了下载'
        else if (widget.access.downloadCourseZip != null && !canSelect)
          '不支持批量下载',
        if (uiNonBlank(file.sizeText) case final size?) '约 $size',
        ?uiNonBlank(file.uploadedAtText),
      ].join(' · '),
      selecting: selecting,
      selected: _selection?.contains(file.id) == true,
      enabled:
          idle &&
          (selecting ? canSelect : file.isFolder || canDownload || canSelect),
      onLongPress: canSelect ? () => _toggle(file) : null,
      onMore: null,
      onTap: selecting
          ? () => _toggle(file)
          : file.isFolder
          ? () => _enter(file)
          : canDownload
          ? () => _download(file)
          : null,
      trailing: file.isFolder
          ? const Padding(
              padding: EdgeInsets.all(12),
              child: Icon(Icons.chevron_right),
            )
          : _downloadingId == file.id
          ? const Padding(
              padding: EdgeInsets.all(12),
              child: SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : canDownload
          ? IconButton(
              tooltip: '下载',
              onPressed: idle ? () => _download(file) : null,
              icon: const Icon(Icons.download_outlined, size: 22),
            )
          : null,
    );
  }
}

final class _CourseChoice {
  const _CourseChoice(this.id, this.name);
  final String id, name;
}

class _CourseRow extends StatelessWidget {
  const _CourseRow({
    required this.course,
    required this.selected,
    required this.onTap,
  });
  final SpocCourse course;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(course.name, style: theme.textTheme.bodyMedium),
                  if (uiNonBlank(course.teacher) case final teacher?)
                    Text(
                      teacher,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            if (selected) Icon(Icons.check, size: 20, color: colors.primary),
          ],
        ),
      ),
    );
  }
}
