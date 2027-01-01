import '../../theme.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import '../../shared/loading.dart';
import '../../common/search_field.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';
import 'cache.dart';
import 'chrome.dart';
import 'dialogs.dart';
import 'format.dart';
import 'location.dart';
import 'recycle_page.dart';
import 'revisions_page.dart';
import 'selection.dart';
import 'share_form.dart';
import 'shares_page.dart';
import 'sheets.dart';
import 'write_flow.dart';
import 'create_menu.dart';
import '../../shared/app_bar_slot.dart'
    show UiUtilitySyncScope, UiUtilitySyncState;
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/dialogs/form_page.dart' show showUiPage;
import '../../shared/feedback.dart';
import '../../shared/layout/page_transition.dart' show UiPageTransition;
import '../../shared/refresh.dart';
import '../../shared/sync_status.dart';
import '../../shared/transfer_progress.dart';
import '../../common/state_panel.dart';

part 'view_transfer.dart';
part 'view_content.dart';

class BhpanAccess {
  const BhpanAccess({
    this.service,
    this.runWrite,
    this.pickFile,
    this.pickDownload,
    this.previewFile,
    this.recordDeliveryFailure,
  });
  final BhpanService? service;
  final BhpanWriteRunner? runWrite;
  final Future<BhpanLocalFile?> Function()? pickFile;
  final Future<BhpanDownloadDestination?> Function(
    String name,
    bool Function() isCurrent,
  )?
  pickDownload;

  /// 系统预览：宿主提供应用私有临时位置，`deliver` 调起系统预览，`discard` 清理临时文件。
  final Future<BhpanDownloadDestination?> Function(
    String name,
    bool Function() isCurrent,
  )?
  previewFile;
  final UiError Function(BhpanService, Object, StackTrace)?
  recordDeliveryFailure;
}

/// 外壳的返回按钮和系统返回先交给云盘处理：逐级回到上一层，到顶后才退出。
class BhpanBackHandle {
  bool Function()? _handler;
  bool _hasInnerBack = false;
  bool _disposed = false;
  final _revision = ValueNotifier<int>(0);

  Listenable get revision => _revision;
  bool get hasInnerBack => _hasInnerBack;

  void _attach(bool Function() handler, bool hasInnerBack) {
    if (_disposed) return;
    _handler = handler;
    _hasInnerBack = hasInnerBack;
  }

  void _detach(bool Function() handler) {
    if (identical(_handler, handler)) {
      _handler = null;
      _hasInnerBack = false;
    }
  }

  void _syncInnerBack(bool value) {
    if (_disposed || _hasInnerBack == value) return;
    _hasInnerBack = value;
    _revision.value++;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _handler = null;
    _hasInnerBack = false;
    _revision.dispose();
  }

  /// 云盘消费了这次返回时为 true。
  bool handleBack() => !_disposed && (_handler?.call() ?? false);
}

enum BhpanSortKey { name, modified, size }

/// 校园与空间指标共用的云盘页面。
class BhpanView extends StatefulWidget {
  const BhpanView({
    required this.access,
    this.backHandle,
    this.scopeKey,
    this.connecting = false,
    this.initialPath = const [],
    super.key,
  });
  final BhpanAccess access;
  final BhpanBackHandle? backHandle;
  final Object? scopeKey;
  final bool connecting;
  final List<String> initialPath;
  @override
  State<BhpanView> createState() => _BhpanViewState();
}

class _BhpanViewState extends State<BhpanView> {
  static const _syncKey = 'bhpan';

  /// 当前位置的根：个人文档库、某类文档库列表或收到的分享。
  BhpanRead _base = const BhpanRead(BhpanReadView.personalRoot);
  BhpanRead _query = const BhpanRead(BhpanReadView.personalRoot);
  BhpanRootKind _rootKind = BhpanRootKind.personal;
  final _trail = <BhpanItem>[];

  /// 个人文档库自动进入唯一根目录，该层不显示在路径里，也不能再向上返回。
  int _baseDepth = 0;
  BhpanPage? _page;
  (BhpanPage?, String, BhpanSortKey, bool)? _listingKey;
  List<BhpanItem> _listing = const [];
  Object? _error;
  String _filter = '';
  final _search = TextEditingController();
  final _keys = FocusNode(debugLabel: 'bhpan-keys');
  final _createMenu = GlobalKey<BhpanCreateMenuState>();
  final _searchFocus = FocusNode(debugLabel: 'bhpan-search');
  bool _searchVisible = false;
  bool _loading = false, _working = false;
  bool _pageFromCache = false;
  bool _needsLocationRecovery = false;
  bool _reconnectMayInvalidateHandles = false;
  BhpanSortKey _sort = BhpanSortKey.name;
  bool _ascending = true;
  int _generation = 0;
  final _scope = ValueNotifier<int>(0);
  Object? _mutationActivity;
  final _selected = <String>{};
  List<(String, BhpanBatchStatus)>? _batchResults;
  final _transfer = TransferProgressTracker();
  BhpanQuota? _quota;
  bool _initialPathApplied = false;
  bool _globalSearch = false;
  bool _searchingGlobal = false;
  bool _loadingMoreSearch = false;
  BhpanSearchResult? _searchResult;
  Object? _searchError;
  int _searchGeneration = 0;
  BhpanService? get _service => widget.access.service;
  BhpanMemoryCache? get _cache => _service == null
      ? null
      : BhpanMemoryCache.of(_service!, scopeKey: widget.scopeKey);
  bool get _writable =>
      widget.access.runWrite != null &&
      !_working &&
      !_loading &&
      !widget.connecting &&
      !_needsLocationRecovery;
  bool get _busy => _loading || _working || widget.connecting;
  bool get _canBrowse =>
      !_working &&
      !widget.connecting &&
      !_needsLocationRecovery &&
      (!_loading || _page != null);
  bool get _received => _base.view == BhpanReadView.receivedShare;

  bool get _hasInnerBack =>
      _selected.isNotEmpty || _searchVisible || _trail.length > _baseDepth;

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    widget.backHandle?._syncInnerBack(_hasInnerBack);
  }

  bool _seedPersonalRootFromCache() {
    final cache = _cache;
    final cachedRoot = cache?.personalRoot;
    if (cache == null || cachedRoot == null) return false;
    final cachedPage = cache.directoryPage(cachedRoot.handle);
    if (cachedPage == null) return false;
    _trail
      ..clear()
      ..add(cachedRoot);
    _baseDepth = 1;
    _query = BhpanRead(BhpanReadView.directory, target: cachedRoot.handle);
    _page = cachedPage;
    _pageFromCache = true;
    return true;
  }

  @override
  void initState() {
    super.initState();
    widget.backHandle?._attach(_handleBack, _hasInnerBack);
    if (!widget.connecting) {
      final seeded = _seedPersonalRootFromCache();
      unawaited(_load(keep: seeded));
      unawaited(_loadQuota());
    }
  }

  @override
  void didUpdateWidget(covariant BhpanView old) {
    super.didUpdateWidget(old);
    if (!identical(old.backHandle, widget.backHandle)) {
      old.backHandle?._detach(_handleBack);
      widget.backHandle?._attach(_handleBack, _hasInnerBack);
    }
    if (!identical(old.access.service, _service) ||
        old.scopeKey != widget.scopeKey ||
        (old.connecting && !widget.connecting)) {
      final reconnected = old.connecting && !widget.connecting;
      final sameAccount =
          widget.scopeKey != null && old.scopeKey == widget.scopeKey;
      _needsLocationRecovery = sameAccount && _trail.isNotEmpty;
      if (_needsLocationRecovery || reconnected) _cache?.clearAll();
      _reconnectMayInvalidateHandles = false;
      _scope.value++;
      _mutationActivity = null;
      _working = false;
      _transfer.reset();
      _batchResults = null;
      _quota = null;
      _initialPathApplied = false;
      _generation++;
      _selected.clear();
      if (!sameAccount) {
        _page = null;
        _pageFromCache = false;
        _trail.clear();
        _baseDepth = 0;
        _clearSearch();
        _rootKind = BhpanRootKind.personal;
        _base = _query = const BhpanRead(BhpanReadView.personalRoot);
      }
      final innerBack = _hasInnerBack;
      if (widget.backHandle?.hasInnerBack != innerBack) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.backHandle?._syncInnerBack(_hasInnerBack);
        });
      }
      if (!widget.connecting) {
        if (!sameAccount && !reconnected && _seedPersonalRootFromCache()) {
          unawaited(_load(keep: true));
        } else {
          unawaited(_load(keep: sameAccount));
        }
        unawaited(_loadQuota());
      }
    }
  }

  @override
  void deactivate() {
    UiUtilitySyncScope.publish(context, _syncKey, null);
    super.deactivate();
  }

  @override
  void dispose() {
    widget.backHandle?._detach(_handleBack);
    _scope.value++;
    _scope.dispose();
    _search.dispose();
    _keys.dispose();
    _searchFocus.dispose();
    _transfer.dispose();
    _generation++;
    super.dispose();
  }

  void _update(VoidCallback change) {
    if (mounted) setState(change);
  }

  Widget _dialogScope(Widget child) =>
      UiScopeBoundary(generation: _scope, child: child);
  bool _current(int generation) => mounted && generation == _generation;
  String _message(Object e) => e is UiError ? e.message : '操作失败，请检查网络后重试';
  void _notify(
    String message, [
    UbaaFeedbackKind kind = UbaaFeedbackKind.info,
  ]) {
    if (mounted) UbaaFeedback.show(context, message, kind: kind);
  }

  void _notifyError(Object error) {
    if (mounted) {
      UbaaFeedback.show(
        context,
        _message(error),
        error: error is UiError ? error : null,
        kind: UbaaFeedbackKind.error,
      );
    }
  }

  /// 页面快捷键节点已持有焦点，SearchBar 的 autoFocus 不生效，这里显式聚焦。
  void _openSearch() {
    setState(() => _searchVisible = true);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _searchFocus.requestFocus(),
    );
  }

  void _clearSearch() {
    _searchVisible = false;
    _globalSearch = false;
    _searchingGlobal = false;
    _loadingMoreSearch = false;
    _searchResult = null;
    _searchError = null;
    _searchGeneration++;
    _filter = '';
    _search.clear();
    // 搜索框移除后焦点收回页面，⌘F 等快捷键继续可用。
    _keys.requestFocus();
  }

  /// [keep] 为 true 时保留当前列表（刷新、缓存命中、写入后回读），否则显示骨架。
  Future<void> _load({bool reconnect = false, bool keep = false}) async {
    final service = _service;
    if (service == null || widget.connecting) return;
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _selected.clear();
      if (!keep) _page = null;
    });
    try {
      if (reconnect) {
        // 重登开始时就可能清空旧句柄。后续读取只有遇到失效句柄时才恢复路径。
        _reconnectMayInvalidateHandles = true;
        _cache?.clearAll();
        await service.login();
      }
      if (!_current(generation)) return;
      if (reconnect) _needsLocationRecovery = true;
      if (!_needsLocationRecovery) {
        try {
          await _readLocation(service, generation);
          return;
        } on UiError catch (error) {
          if (!_current(generation)) return;
          if (error.code != UbaaErrorCode.invalidInput ||
              _query.view != BhpanReadView.directory) {
            rethrow;
          }
          if (_pageFromCache &&
              _base.view == BhpanReadView.personalRoot &&
              _trail.length <= 1) {
            _cache?.clearAll();
            setState(() {
              _trail.clear();
              _baseDepth = 0;
              _query = const BhpanRead(BhpanReadView.personalRoot);
              _page = null;
              _pageFromCache = false;
            });
            await _readLocation(service, generation);
            return;
          }
          if (!_pageFromCache && !_reconnectMayInvalidateHandles) {
            rethrow;
          }
          _needsLocationRecovery = true;
        }
      }
      _cache?.clearAll();
      final restored = await restoreBhpanLocation(
        service,
        _base,
        List.of(_trail),
        () => _current(generation),
      );
      if (restored == null || !_current(generation)) return;
      if (!_received) {
        final cache = _cache;
        if (cache != null) {
          if (_base.view == BhpanReadView.personalRoot &&
              restored.$2.isNotEmpty) {
            cache.personalRoot = restored.$2.first;
          }
          cache.putPage(restored.$3, restored.$1);
        }
      }
      setState(() {
        _page = restored.$1;
        _pageFromCache = false;
        _selected.retainAll({
          for (final item in restored.$1.items) item.handle,
        });
        _trail
          ..clear()
          ..addAll(restored.$2);
        _query = restored.$3;
        _baseDepth =
            _base.view == BhpanReadView.personalRoot && _trail.isNotEmpty
            ? 1
            : 0;
        _needsLocationRecovery = false;
        _reconnectMayInvalidateHandles = false;
      });
    } on Object catch (e) {
      if (_current(generation))
        setState(() {
          _error = e;
          if (!keep) {
            _page = null;
            _pageFromCache = false;
          }
        });
    } finally {
      if (_current(generation)) setState(() => _loading = false);
    }
  }

  Future<void> _refresh() => _load(keep: true);

  Future<void> _loadWithCache({
    BhpanPage? cached,
    bool inheritCachedSource = false,
  }) async {
    _clearSearch();
    final page =
        cached ??
        (_received || _needsLocationRecovery ? null : _cache?.pageFor(_query));
    if (page != null) _page = page;
    _pageFromCache = page != null || inheritCachedSource;
    await _load(keep: page != null);
  }

  Future<void> _open(BhpanItem item) async {
    if (!item.isFolder ||
        item.scope == BhpanScope.recycle ||
        _needsLocationRecovery)
      return;
    final fromCachedParent = _pageFromCache;
    _trail.add(item);
    _query = BhpanRead(BhpanReadView.directory, target: item.handle);
    await _loadWithCache(inheritCachedSource: fromCachedParent);
  }

  Future<void> _goTo(int trailIndex) async {
    _trail.removeRange(trailIndex + 1, _trail.length);
    _query = BhpanRead(BhpanReadView.directory, target: _trail.last.handle);
    await _loadWithCache();
  }

  Future<void> _goRoot() async {
    if (_baseDepth > 0 && _trail.isNotEmpty) return _goTo(_baseDepth - 1);
    _trail.clear();
    _query = _base;
    await _loadWithCache();
  }

  bool _handleBack() {
    if (_selected.isNotEmpty) {
      setState(_selected.clear);
      return true;
    }
    if (_searchVisible) {
      setState(_clearSearch);
      return true;
    }
    if (_trail.length <= _baseDepth) return false;
    unawaited(_trail.length >= 2 ? _goTo(_trail.length - 2) : _goRoot());
    return true;
  }

  Future<void> _switchLibrary(BhpanRootKind kind) async {
    _needsLocationRecovery = false;
    _rootKind = kind;
    _trail.clear();
    _baseDepth = 0;
    _base = _query = kind == BhpanRootKind.personal
        ? const BhpanRead(BhpanReadView.personalRoot)
        : BhpanRead(BhpanReadView.roots, root: kind);
    BhpanPage? cached;
    if (kind == BhpanRootKind.personal) {
      final root = _cache?.personalRoot;
      final page = root == null ? null : _cache?.directoryPage(root.handle);
      if (root != null && page != null) {
        _trail.add(root);
        _baseDepth = 1;
        cached = page;
      }
    }
    await _loadWithCache(cached: cached);
  }

  Future<void> _places() async {
    final choice = await showBhpanPlaces(
      context,
      current: _received ? null : _rootKind,
      boundary: _dialogScope,
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case BhpanLibraryChoice(:final kind):
        await _switchLibrary(kind);
      case BhpanToolChoice(tool: BhpanTool.shares):
        await _openShares();
      case BhpanToolChoice(tool: BhpanTool.recycle):
        await _openRecycle();
      case BhpanToolChoice(tool: BhpanTool.openLink):
        await _receivedShare();
    }
  }

  Future<void> _push(Widget Function(VoidCallback onChanged) buildPage) async {
    final service = _service;
    final generation = _generation;
    var changed = false;
    // 回收站、分享管理：宽窗口为大对话框，不盖住侧边栏。
    await showUiPage<void>(
      context,
      dialogWidth: 720,
      fixedHeight: true,
      builder: (_) => _dialogScope(
        buildPage(() {
          changed = true;
          if (service != null) BhpanMemoryCache.of(service).clearPages();
        }),
      ),
    );
    if (changed && _current(generation)) {
      await _refresh();
    }
  }

  Future<void> _openShares({BhpanItem? item}) async {
    final service = _service;
    if (service == null) return;
    await _push(
      (onChanged) => BhpanSharesPage(
        service: service,
        runWrite: widget.access.runWrite,
        scope: _scope,
        item: item,
        onChanged: onChanged,
      ),
    );
  }

  Future<void> _openRevisions(BhpanItem item) async {
    final service = _service;
    if (service == null || item.isFolder) return;
    await _push(
      (onChanged) => BhpanRevisionsPage(
        service: service,
        item: item,
        scope: _scope,
        pickDownload: widget.access.pickDownload,
        writable: widget.access.runWrite != null && !_working,
        onChanged: onChanged,
      ),
    );
  }

  Future<void> _loadQuota() async {
    final service = _service;
    if (service == null || widget.connecting) return;
    try {
      final quota = await service.quota();
      if (mounted && identical(service, _service)) {
        setState(() => _quota = quota);
      }
    } on Object {
      // 配额展示失败不阻塞文件列表。
    }
  }

  Future<void> _openRecycle() async {
    final service = _service;
    if (service == null) return;
    await _push(
      (onChanged) => BhpanRecyclePage(
        service: service,
        runWrite: widget.access.runWrite,
        scope: _scope,
        onChanged: onChanged,
      ),
    );
  }

  Future<ActionResult?> _mutate(
    BhpanMutation request, [
    BhpanWriteStyle style = const BhpanWriteStyle(),
    bool rethrowErrors = false,
  ]) async {
    final run = widget.access.runWrite;
    if (run == null || _working) return null;
    final service = _service;
    final generation = _generation;
    final activity = Object();
    _mutationActivity = activity;
    setState(() => _working = true);
    try {
      final result = await run(request, style);
      if (result != null && result.success && service != null) {
        BhpanMemoryCache.of(service).clearPages();
      }
      if (!_current(generation) || result == null) return null;
      bhpanShowOutcome(context, request.kind, result);
      final share = result.bhpanReceipt?.share;
      if (share != null) {
        await bhpanShowShareLink(
          context,
          service: _service!,
          share: share,
          boundary: _dialogScope,
          isCurrent: () => _current(generation),
        );
      } else if (result.success) {
        _mutationActivity = null;
        _working = false;
        await _load(keep: true);
      }
      return result;
    } on Object catch (e) {
      if (rethrowErrors) rethrow;
      if (_current(generation)) _notifyError(e);
      return null;
    } finally {
      if (mounted && identical(_mutationActivity, activity))
        setState(() {
          _mutationActivity = null;
          _working = false;
        });
    }
  }

  String get _rootLabel => _received ? '收到的分享' : bhpanLibraryNames[_rootKind]!;

  /// 详细信息里的位置：根名称加上已进入的目录。
  String get _locationText =>
      [_rootLabel, for (final f in _trail.skip(_baseDepth)) f.name].join(' / ');

  List<BhpanAction> _actionsFor(BhpanItem item) =>
      item.scope == BhpanScope.receivedShare
      ? const [
          BhpanAction.download,
          BhpanAction.saveToMine,
          BhpanAction.details,
        ]
      : const [
          BhpanAction.download,
          BhpanAction.share,
          BhpanAction.move,
          BhpanAction.rename,
          BhpanAction.copy,
          BhpanAction.details,
          BhpanAction.revisions,
          BhpanAction.shareRecords,
          BhpanAction.recycle,
        ];

  List<BhpanAction> _actionsForItem(BhpanItem item) => [
    for (final action in _actionsFor(item))
      if (!(action == BhpanAction.revisions && item.isFolder)) action,
  ];

  bool _actionEnabled(BhpanAction a) => switch (a) {
    BhpanAction.details ||
    BhpanAction.revisions ||
    BhpanAction.shareRecords => !_busy,
    BhpanAction.download => !_busy && widget.access.pickDownload != null,
    BhpanAction.view => !_busy && widget.access.previewFile != null,
    _ => _writable,
  };

  Future<ActionResult?> _action(
    BhpanAction action,
    BhpanItem item, {
    BhpanWriteStyle style = const BhpanWriteStyle(),
  }) async {
    final service = _service;
    if (service == null) return null;
    final generation = _generation;
    try {
      switch (action) {
        case BhpanAction.details:
          await _showDetails(item);
          return null;
        case BhpanAction.revisions:
          await _openRevisions(item);
          return null;
        case BhpanAction.shareRecords:
          await _openShares(item: item);
          return null;
        case BhpanAction.download:
          await _download([item]);
          return null;
        case BhpanAction.rename:
          final name = await bhpanText(
            context,
            scope: _scope,
            title: '重命名',
            label: '新名称',
            initial: item.name,
            action: '重命名',
          );
          if (!_current(generation) || name == null || name == item.name)
            return null;
          return await _mutate(
            BhpanMutation(
              BhpanMutationKind.rename,
              target: item.handle,
              name: name,
            ),
            const BhpanWriteStyle(confirmed: true),
          );
        case BhpanAction.move || BhpanAction.copy || BhpanAction.saveToMine:
          final verb = action == BhpanAction.move
              ? '移动'
              : action == BhpanAction.copy
              ? '复制'
              : '保存';
          final dest = await bhpanDestination(
            context,
            service,
            scope: _scope,
            title: '$verb「${item.name}」到…',
            action: '$verb到此处',
            exclude: {item.handle},
            start: action == BhpanAction.saveToMine ? null : _personalStart,
            disabledTarget: action == BhpanAction.move
                ? _trail.lastOrNull?.handle
                : null,
          );
          if (!_current(generation) || dest == null) return null;
          return await _mutate(
            BhpanMutation(
              action == BhpanAction.move
                  ? BhpanMutationKind.move
                  : BhpanMutationKind.copy,
              target: item.handle,
              destination: dest.handle,
            ),
          );
        case BhpanAction.share:
          final settings = await bhpanShareDialog(
            context,
            scope: _scope,
            title: item.name,
            isFolder: item.isFolder,
          );
          if (!_current(generation) || settings == null) return null;
          return await _mutate(
            BhpanMutation(
              BhpanMutationKind.createShare,
              target: item.handle,
              settings: settings,
            ),
          );
        case BhpanAction.recycle:
          return await _mutate(
            BhpanMutation(BhpanMutationKind.recycle, target: item.handle),
            style,
          );
        case BhpanAction.view:
          await _download([item], preview: true);
          return null;
        case BhpanAction.restore ||
            BhpanAction.restoreRename ||
            BhpanAction.deleteForever:
          return null;
      }
    } on Object catch (e) {
      if (_current(generation)) _notifyError(e);
      return null;
    }
  }

  bool _canPreview(BhpanItem item) =>
      widget.access.previewFile != null && bhpanPreviewable(item);

  /// 点文件：可预览且不太大时直接打开，其余弹出下载面板（仍可选择查看）。
  Future<void> _tapFile(BhpanItem item) async {
    if (_canPreview(item) && (item.bytes ?? 0) <= bhpanPreviewLimit) {
      await _download([item], preview: true);
      return;
    }
    await _showDetails(item, primary: true);
  }

  Future<void> _showDetails(BhpanItem item, {bool primary = false}) async {
    final service = _service;
    if (service == null) return;
    final action = await showBhpanDetails(
      context,
      item: item,
      location: _locationText,
      folderSize: () => service.size(item.handle),
      primary: primary
          ? [BhpanAction.download, if (_canPreview(item)) BhpanAction.view]
          : const [],
      enabled: _actionEnabled,
      boundary: _dialogScope,
    );
    if (action != null && mounted) await _action(action, item);
  }

  Future<void> _receivedShare() async {
    final generation = _generation;
    final input = await bhpanOpenShareDialog(context, scope: _scope);
    if (!_current(generation) || input == null) return;
    _trail.clear();
    _baseDepth = 0;
    _clearSearch();
    _pageFromCache = false;
    _base = _query = BhpanRead(
      BhpanReadView.receivedShare,
      link: input.$1,
      password: input.$2,
    );
    final expected = _generation + 1;
    await _load();
    if (!_current(expected)) return;
    final items = _page?.items;
    if (items != null && items.length == 1 && items.first.isFolder)
      await _open(items.first);
  }

  Future<void> _newFolder() async {
    if (_trail.isEmpty) return;
    final parent = _trail.last;
    final generation = _generation;
    final name = await bhpanText(
      context,
      scope: _scope,
      title: '新建文件夹',
      label: '名称',
      action: '新建',
    );
    if (!_current(generation) || name == null) return;
    await _mutate(
      BhpanMutation(
        BhpanMutationKind.createFolder,
        target: parent.handle,
        name: name,
      ),
      const BhpanWriteStyle(confirmed: true),
    );
  }

  List<BhpanItem> get _selectedItems =>
      _page?.items.where((i) => _selected.contains(i.handle)).toList() ??
      const [];

  Future<void> _batch(BhpanAction action) async {
    final items = _selectedItems;
    if (action == BhpanAction.download) {
      await _download(items);
      return;
    }
    final service = _service;
    if (service == null || items.isEmpty) return;
    final generation = _generation;
    final kind = switch (action) {
      BhpanAction.move => BhpanMutationKind.move,
      BhpanAction.copy => BhpanMutationKind.copy,
      _ => BhpanMutationKind.recycle,
    };
    BhpanItem? destination;
    if (kind != BhpanMutationKind.recycle) {
      destination = await bhpanDestination(
        context,
        service,
        scope: _scope,
        title:
            '${action == BhpanAction.move ? '移动' : '复制'} ${items.length} 项到…',
        action: action == BhpanAction.move ? '移动到此处' : '复制到此处',
        exclude: {for (final i in items) i.handle},
        start: _personalStart,
        disabledTarget: action == BhpanAction.move
            ? _trail.lastOrNull?.handle
            : null,
      );
      if (!_current(generation) || destination == null) return;
    }
    if (!mounted ||
        !await bhpanConfirmBatch(
          context,
          kind: kind,
          items: items,
          destination: destination?.name,
          boundary: _dialogScope,
        ) ||
        !_current(generation))
      return;
    setState(() => _batchResults = null);
    final results = await bhpanRunBatch(
      items,
      (item) => _mutate(
        BhpanMutation(
          kind,
          target: item.handle,
          destination: destination?.handle,
        ),
        const BhpanWriteStyle(confirmed: true),
        true,
      ),
      isCurrent: () => mounted && identical(service, _service),
    );
    if (mounted && results != null)
      setState(() {
        _batchResults = results;
        _selected.clear();
      });
  }

  /// 目标选择从当前个人目录开始；其他文档库只能选个人文档库作为目标。
  List<BhpanItem>? get _personalStart =>
      !_received && _rootKind == BhpanRootKind.personal && _baseDepth > 0
      ? List.of(_trail)
      : null;

  bool get _canUpload =>
      !_busy &&
      widget.access.pickFile != null &&
      widget.access.runWrite != null &&
      _trail.isNotEmpty &&
      _trail.last.isFolder &&
      _trail.last.scope != BhpanScope.recycle;

  /// 收到的分享不能新建目录；其他文档库是否可写由服务端判断，失败时说明原因。
  bool get _canCreateFolder =>
      !_received &&
      widget.access.runWrite != null &&
      _trail.isNotEmpty &&
      _trail.last.scope == BhpanScope.personal &&
      _query.view == BhpanReadView.directory;

  /// 只有个人文档库先试秒传。
  bool get _tryFastUpload => !_received && _rootKind == BhpanRootKind.personal;

  int _compare(BhpanItem a, BhpanItem b) {
    if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
    final order = switch (_sort) {
      BhpanSortKey.name => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      BhpanSortKey.modified => (a.modifiedAtTime ?? DateTime(0)).compareTo(
        b.modifiedAtTime ?? DateTime(0),
      ),
      BhpanSortKey.size => (a.bytes ?? 0).compareTo(b.bytes ?? 0),
    };
    return _ascending ? order : -order;
  }

  @override
  Widget build(BuildContext context) {
    final hasScope = UiUtilitySyncScope.hasScope(context);
    if (_service == null) {
      if (hasScope) UiUtilitySyncScope.publish(context, _syncKey, null);
      return const UiStatePanel(
        icon: Icons.cloud_off_outlined,
        title: '此版本暂不支持云盘',
      );
    }
    if (hasScope) {
      UiUtilitySyncScope.publish(
        context,
        _syncKey,
        UiUtilitySyncState(
          onRefresh: _busy ? null : _refresh,
          busy: _loading && _page != null,
        ),
      );
    }
    final items = _visibleItems();
    final selecting = _selected.isNotEmpty;
    final all = _page?.items ?? const <BhpanItem>[];
    final body = _buildBody(items, all, selecting);
    final showFab =
        !selecting && _page != null && (_canUpload || _canCreateFolder);
    // 桌面快捷键：⌘/Ctrl+F 打开搜索，Esc 先收起创建菜单、再退出多选、最后关闭搜索。
    void escape() {
      if (_createMenu.currentState?.closeIfOpen() ?? false) {
        return;
      } else if (_selected.isNotEmpty) {
        setState(_selected.clear);
      } else if (_searchVisible) {
        setState(_clearSearch);
      }
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): escape,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _openSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _openSearch,
      },
      child: Focus(
        focusNode: _keys,
        autofocus: true,
        child: Stack(
          children: [
            // 云盘行内边距按手机 16 设计；宽屏补齐到页面统一左右边线。
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal:
                      UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width) -
                      16,
                ),
                child: body,
              ),
            ),
            if (showFab)
              Positioned.fill(
                child: BhpanCreateMenu(
                  key: _createMenu,
                  enabled: !_busy,
                  onUpload: _canUpload ? _upload : null,
                  onUploadWithPolicy: _canUpload
                      ? _uploadSelectingPolicy
                      : null,
                  onNewFolder: _canCreateFolder ? _newFolder : null,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
