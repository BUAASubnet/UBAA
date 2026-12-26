import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/chip_strip.dart';
import '../../common/detail_fields.dart';
import '../../common/state_panel.dart';
import '../../common/tag.dart';
import '../../shared/create_button.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/date_range.dart';
import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/dialogs/sheet.dart';
import '../../shared/feedback.dart';
import '../../shared/loading.dart';
import '../../shared/refresh.dart';
import '../../shared/when.dart';
import '../../theme.dart';
import 'access.dart';

part 'detail.dart';
part 'filters.dart';
part 'form.dart';
part 'review.dart';

UiError _repairError(Object error, String fallback) => error is UiError
    ? error
    : UiError(
        code: UbaaErrorCode.internalError,
        title: fallback,
        message: fallback,
      );

bool _repairUnknown(Object error, UiError issue) =>
    error is! UiError ||
    issue.action == UiErrorAction.verify ||
    issue.code == UbaaErrorCode.networkError ||
    issue.code == UbaaErrorCode.timeout;

String _repairTwo(int value) => value.toString().padLeft(2, '0');
String _repairMonth(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${_repairTwo(date.month)}';
String _repairDate(DateTime date) =>
    '${_repairMonth(date)}-${_repairTwo(date.day)}';

/// 随手拍独立页面：报修与咨询诉求放在同一列表，不参与首页后台刷新。
class RepairView extends StatefulWidget {
  const RepairView({
    required this.access,
    this.scopeKey,
    this.connecting = false,
    this.writesEnabled = true,
    super.key,
  });

  final RepairAccess? access;
  final Object? scopeKey;
  final bool connecting;
  final bool writesEnabled;

  @override
  State<RepairView> createState() => _RepairViewState();
}

class _RepairViewState extends State<RepairView> {
  late DateTime _repairStart;
  late DateTime _repairEnd;
  late DateTime _requestStart;
  late DateTime _requestEnd;
  RepairKind _kind = RepairKind.repair;
  bool _loading = false;
  final _scope = ValueNotifier<int>(0);
  UiError? _error;
  RepairListQuery? _query;
  List<RepairRecord> _records = [];
  int _revision = 0;
  final _details = <String, RepairDetail>{};
  final _detailLoading = <String>{};
  final _detailErrors = <String, UiError>{};
  final _expanded = <String>{};

  @override
  void initState() {
    super.initState();
    final now = _day(uiCampusNow());
    _repairStart = _month(now);
    _repairEnd = _month(now);
    _requestEnd = now;
    _requestStart = _day(now.subtract(const Duration(days: 29)));
    if (!widget.connecting) unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant RepairView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.access, widget.access) ||
        oldWidget.scopeKey != widget.scopeKey ||
        (oldWidget.connecting && !widget.connecting)) {
      final sameAccount =
          widget.scopeKey != null && oldWidget.scopeKey == widget.scopeKey;
      _revision++;
      _scope.value++;
      _detailLoading.clear();
      _detailErrors.clear();
      final resetData =
          !sameAccount || !identical(oldWidget.access, widget.access);
      if (resetData) {
        _records = [];
        _details.clear();
        _expanded.clear();
        _query = null;
        _error = null;
      }
      if (!widget.connecting) unawaited(_load(reset: true));
    }
  }

  @override
  void dispose() {
    _revision++;
    _scope.value++;
    _scope.dispose();
    super.dispose();
  }

  DateTime _day(DateTime value) => DateTime(value.year, value.month, value.day);
  DateTime _month(DateTime value) => DateTime(value.year, value.month);

  void _applyRepairRange(DateTimeRange range) {
    setState(() {
      _repairStart = _month(range.start);
      _repairEnd = _month(range.end);
    });
  }

  void _applyRequestRange(DateTime start, DateTime end) {
    setState(() {
      _requestStart = start;
      _requestEnd = end;
    });
  }

  String _recordKey(RepairRecord record) =>
      '${record.kind.name}:${record.billId}:${record.billNo}';

  RepairListQuery _currentQuery() => switch (_kind) {
    RepairKind.repair => RepairListQuery(
      kind: RepairKind.repair,
      start: _repairMonth(_repairStart),
      end: _repairMonth(_repairEnd),
    ),
    RepairKind.request => RepairListQuery(
      kind: RepairKind.request,
      start: _repairDate(_requestStart),
      end: _repairDate(_requestEnd),
    ),
  };

  void _switchKind(RepairKind kind) {
    if (kind == _kind || _loading) return;
    setState(() {
      _kind = kind;
      _expanded.clear();
      _details.clear();
      _detailLoading.clear();
      _detailErrors.clear();
    });
    unawaited(_load(reset: true));
  }

  Future<bool> _load({bool reset = false}) async {
    final access = widget.access;
    if (access == null || widget.connecting) return false;
    final query = _currentQuery();
    final revision = ++_revision;
    setState(() {
      _loading = true;
      _error = null;
      if (reset) {
        _records = [];
        _details.clear();
        _expanded.clear();
        _query = null;
      }
    });
    try {
      final result = await access.service.list(query);
      if (!mounted || revision != _revision) return false;
      final keys = result.data.items.map(_recordKey).toSet();
      setState(() {
        _records = result.data.items;
        _query = query;
        _details.removeWhere((key, _) => !keys.contains(key));
        _expanded.removeWhere((key) => !keys.contains(key));
        _detailLoading.removeWhere((key) => !keys.contains(key));
        _detailErrors.removeWhere((key, _) => !keys.contains(key));
      });
      for (final record in _records) {
        final key = _recordKey(record);
        if (_expanded.contains(key) && !_details.containsKey(key)) {
          unawaited(_readDetail(record));
        }
      }
      return true;
    } on Object catch (error) {
      if (mounted && revision == _revision) {
        setState(() => _error = _repairError(error, '读取失败，请稍后重试'));
      }
      return false;
    } finally {
      if (mounted && revision == _revision) setState(() => _loading = false);
    }
  }

  Future<void> _readDetail(RepairRecord record) async {
    final access = widget.access;
    final query = _query;
    final key = _recordKey(record);
    if (access == null ||
        query == null ||
        widget.connecting ||
        _detailLoading.contains(key)) {
      return;
    }
    setState(() {
      _detailLoading.add(key);
      _detailErrors.remove(key);
    });
    try {
      final result = await access.service.detail(
        query,
        billId: record.billId,
        billNo: record.billNo,
      );
      if (!mounted || !_detailLoading.contains(key)) return;
      setState(() => _details[key] = result.data);
    } on Object catch (error) {
      if (mounted && _detailLoading.contains(key)) {
        setState(() {
          _detailErrors[key] = _repairError(error, '详情读取失败，请重试');
        });
      }
    } finally {
      if (mounted && _detailLoading.remove(key)) setState(() {});
    }
  }

  void _toggleDetail(RepairRecord record) {
    final key = _recordKey(record);
    final open = !_expanded.contains(key);
    setState(() {
      if (open) {
        _expanded.add(key);
      } else {
        _expanded.remove(key);
      }
    });
    if (open && !_details.containsKey(key)) unawaited(_readDetail(record));
  }

  Future<void> _openCreate() async {
    final access = widget.access;
    if (access == null ||
        !widget.writesEnabled ||
        widget.connecting ||
        _loading) {
      return;
    }
    final kind = await showUiSheet<RepairKind>(
      context,
      builder: (sheetContext) => UiScopeBoundary(
        generation: _scope,
        child: UiSheetBody(
          title: '新建',
          children: [
            ListTile(
              leading: const Icon(Icons.build_outlined),
              title: const Text('报修'),
              subtitle: const Text('提交后勤维修申请'),
              onTap: () => Navigator.pop(sheetContext, RepairKind.repair),
            ),
            ListTile(
              leading: const Icon(Icons.feedback_outlined),
              title: const Text('咨询与诉求'),
              subtitle: const Text('提交咨询、投诉或建议'),
              onTap: () => Navigator.pop(sheetContext, RepairKind.request),
            ),
          ],
        ),
      ),
    );
    if (!mounted || kind == null) return;
    final outcome = await showUiPage<RepairCreateOutcome>(
      context,
      builder: (_) => UiScopeBoundary(
        generation: _scope,
        child: RepairCreatePage(access: access, kind: kind, generation: _scope),
      ),
    );
    if (!mounted || outcome == null) return;
    if (outcome == RepairCreateOutcome.created) {
      UbaaFeedback.show(
        context,
        kind == RepairKind.repair ? '报修已提交' : '咨询诉求已提交',
        kind: UbaaFeedbackKind.success,
      );
      await _load();
      return;
    }
    final refreshed = await _load();
    if (!mounted) return;
    UbaaFeedback.showWarning(
      context,
      refreshed
          ? '提交结果未确认，已刷新列表，请核对后再决定是否重试'
          : '提交结果未确认，刷新列表失败，请手动刷新核对后再决定是否重试',
      null,
    );
  }

  Future<void> _openReview(RepairRecord record) async {
    final access = widget.access;
    final query = _query;
    final target = record.reviewTarget;
    if (access == null ||
        query == null ||
        target == null ||
        widget.connecting) {
      return;
    }
    final outcome = await showUiPage<RepairReviewOutcome>(
      context,
      builder: (_) => UiScopeBoundary(
        generation: _scope,
        child: RepairReviewPage(
          access: access,
          query: query,
          target: target,
          writesEnabled: widget.writesEnabled,
          generation: _scope,
        ),
      ),
    );
    if (!mounted || outcome == null) return;
    if (outcome == RepairReviewOutcome.submitted) {
      UbaaFeedback.show(context, '评价已提交', kind: UbaaFeedbackKind.success);
    } else {
      final refreshed = await _load();
      if (!mounted) return;
      UbaaFeedback.showWarning(
        context,
        refreshed ? '评价结果未确认，已刷新列表，请核对当前状态' : '评价结果未确认，刷新列表失败，请手动刷新核对当前状态',
        null,
      );
    }
    final key = _recordKey(record);
    if (outcome == RepairReviewOutcome.submitted) {
      await _load();
    }
    if (!mounted) return;
    final updated = _records
        .where((item) => _recordKey(item) == key)
        .firstOrNull;
    if (updated != null && _expanded.contains(key)) {
      unawaited(_readDetail(updated));
    }
  }

  @override
  Widget build(BuildContext context) {
    final access = widget.access;
    if (access == null) {
      return widget.connecting
          ? const LoadingPlaceholder()
          : const UiStatePanel(icon: Icons.block_outlined, title: '此版本暂不支持随手拍');
    }
    final empty = _records.isEmpty;
    final headers = <Widget>[
      Row(
        children: [
          Expanded(
            child: UiChipStrip(
              spacing: 8,
              bleed: true,
              children: [
                ChoiceChip(
                  label: const Text('报修'),
                  selected: _kind == RepairKind.repair,
                  onSelected: _loading
                      ? null
                      : (_) => _switchKind(RepairKind.repair),
                ),
                ChoiceChip(
                  label: const Text('咨询诉求'),
                  selected: _kind == RepairKind.request,
                  onSelected: _loading
                      ? null
                      : (_) => _switchKind(RepairKind.request),
                ),
                ActionChip(
                  avatar: const Icon(Icons.date_range_outlined, size: 18),
                  label: Text(_rangeLabel()),
                  onPressed: _loading ? null : _pickRange,
                ),
              ],
            ),
          ),
          if (Theme.of(context).platform
              case TargetPlatform.macOS ||
                  TargetPlatform.windows ||
                  TargetPlatform.linux ||
                  TargetPlatform.fuchsia)
            IconButton(
              tooltip: '刷新',
              onPressed: _loading ? null : () => _load(),
              icon: _loading && !empty
                  ? const LoadingGlyph()
                  : const Icon(Icons.refresh),
            ),
        ],
      ),
    ];
    final createButton = ubaaPositionedCreateButton(
      key: const ValueKey('repair-create'),
      tooltip: '新建报修或诉求',
      onPressed: widget.writesEnabled && !widget.connecting && !_loading
          ? _openCreate
          : null,
    );
    if (empty) {
      return Stack(
        children: [
          Positioned.fill(
            child: PullToRefresh(
              onRefresh: () => _load(reset: true),
              child: RefreshViewport(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: UbaaTheme.pageInsets(context, top: 8, bottom: 4),
                      child: headers.first,
                    ),
                    if (_loading)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: LoadingPlaceholder(compact: true),
                      )
                    else if (_error case final error?)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: UiInlineRetry(
                          message: error.message,
                          error: error,
                          onRetry: () => _load(reset: true),
                        ),
                      )
                    else
                      const UiStatePanel(
                        compact: true,
                        icon: Icons.inbox_outlined,
                        title: '暂无记录',
                      ),
                  ],
                ),
              ),
            ),
          ),
          createButton,
        ],
      );
    }
    return Stack(
      children: [
        Positioned.fill(
          child: PullToRefresh(
            enabled: !_loading,
            onRefresh: () => _load(),
            child: ListView.builder(
              padding: UbaaTheme.pageInsets(context, top: 8, bottom: 96),
              findChildIndexCallback: (key) {
                if (key is! ValueKey<String>) return null;
                final recordIndex = _records.indexWhere(
                  (record) => _recordKey(record) == key.value,
                );
                if (recordIndex < 0) return null;
                return headers.length + (_error == null ? 0 : 1) + recordIndex;
              },
              itemCount:
                  headers.length + _records.length + (_error == null ? 0 : 1),
              itemBuilder: (context, index) {
                if (index < headers.length) return headers[index];
                final offset = index - headers.length;
                if (_error != null) {
                  if (offset == 0) {
                    final error = _error!;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: UiInlineRetry(
                        message: '刷新失败：${error.message}。以下为上次的记录',
                        error: error,
                        onRetry: _loading ? null : () => _load(),
                      ),
                    );
                  }
                  return _recordCard(context, _records[offset - 1]);
                }
                return _recordCard(context, _records[offset]);
              },
            ),
          ),
        ),
        createButton,
      ],
    );
  }
}
