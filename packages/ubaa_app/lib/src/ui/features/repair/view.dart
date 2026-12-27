import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/chip_strip.dart';
import '../../common/detail_fields.dart';
import '../../common/state_panel.dart';
import '../../common/tag.dart';
import '../../shared/app_bar_slot.dart'
    show UiUtilitySyncScope, UiUtilitySyncState;
import '../../shared/create_button.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/date_range.dart';
import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/dialogs/sheet.dart';
import '../../shared/feedback.dart';
import '../../shared/image_viewer.dart' show UiZoomableImage;
import '../../shared/loading.dart';
import '../../shared/refresh.dart';
import '../../shared/sync_status.dart' show uiIsTouchPlatform;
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
  static const _syncKey = 'repair';
  late DateTime _repairStart;
  late DateTime _repairEnd;
  late DateTime _requestStart;
  late DateTime _requestEnd;
  RepairKind _kind = RepairKind.repair;
  bool _loading = false;
  bool _openingModal = false;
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
    _repairStart = DateTime(now.year, now.month - 11);
    _repairEnd = _month(now);
    _requestEnd = now;
    _requestStart = _repairStart;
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
      final resetData =
          !sameAccount || !identical(oldWidget.access, widget.access);
      _revision++;
      if (resetData) _scope.value++;
      _detailLoading.clear();
      _detailErrors.clear();
      if (resetData) {
        _records = [];
        _details.clear();
        _expanded.clear();
        _query = null;
        _error = null;
      }
      if (widget.access != null && !widget.connecting) {
        unawaited(_load(reset: resetData));
      } else {
        _loading = false;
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
      start: uiFormatIsoMonth(_repairStart),
      end: uiFormatIsoMonth(_repairEnd),
    ),
    RepairKind.request => RepairListQuery(
      kind: RepairKind.request,
      start: uiFormatIsoDate(_requestStart),
      end: uiFormatIsoDate(_requestEnd),
    ),
  };

  void _switchKind(RepairKind kind) {
    if (kind == _kind || _loading || widget.connecting) return;
    _kind = kind;
    unawaited(_load(reset: true));
  }

  Future<void> _refresh() => _load();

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
        _detailLoading.clear();
        _detailErrors.clear();
        _expanded.clear();
        _query = null;
      }
    });
    try {
      final result = await access.service.list(query);
      if (!mounted || revision != _revision) return false;
      final statuses = {
        for (final record in result.data.items)
          _recordKey(record): record.status,
      };
      setState(() {
        for (final record in _records) {
          final key = _recordKey(record);
          if (record.status != statuses[key]) _details.remove(key);
        }
        _records = result.data.items;
        _query = query;
        _expanded.removeWhere((key) => !statuses.containsKey(key));
        _detailLoading.removeWhere((key) => !statuses.containsKey(key));
        _detailErrors.removeWhere((key, _) => !statuses.containsKey(key));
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
        _loading ||
        _openingModal) {
      return;
    }
    _openingModal = true;
    final generation = _scope.value;
    final RepairKind kind;
    final RepairCreateOutcome? outcome;
    try {
      final selected = await showUiSheet<RepairKind>(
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
      if (!mounted || selected == null || generation != _scope.value) return;
      kind = selected;
      outcome = await showUiPage<RepairCreateOutcome>(
        context,
        builder: (_) => UiScopeBoundary(
          generation: _scope,
          child: RepairCreatePage(
            access: access,
            kind: kind,
            generation: _scope,
          ),
        ),
      );
    } finally {
      _openingModal = false;
    }
    if (!mounted || outcome == null || generation != _scope.value) return;
    final today = _day(uiCampusNow());
    final historical = kind == RepairKind.repair
        ? _repairEnd != _month(today)
        : _requestEnd != today;
    final reset = kind != _kind || historical;
    _kind = kind;
    if (historical) {
      if (kind == RepairKind.repair) {
        _repairStart = _repairEnd = _month(today);
      } else {
        _requestStart = _requestEnd = today;
      }
    }
    if (outcome == RepairCreateOutcome.created) {
      UbaaFeedback.show(
        context,
        kind == RepairKind.repair ? '报修已提交' : '咨询诉求已提交',
        kind: UbaaFeedbackKind.success,
      );
      await _load(reset: reset);
      return;
    }
    final refreshed = await _load(reset: reset);
    if (!mounted || generation != _scope.value) return;
    UbaaFeedback.showWarning(
      context,
      refreshed ? '已刷新，请核对最新记录，避免重复提交' : '暂时无法刷新，学校可能已收到申请，请先到随手拍网页核对',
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
        widget.connecting ||
        _openingModal) {
      return;
    }
    _openingModal = true;
    final generation = _scope.value;
    final RepairReviewOutcome? outcome;
    try {
      outcome = await showUiPage<RepairReviewOutcome>(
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
    } finally {
      _openingModal = false;
    }
    if (!mounted || generation != _scope.value || outcome == null) return;
    if (outcome == RepairReviewOutcome.submitted) {
      UbaaFeedback.show(context, '评价已提交', kind: UbaaFeedbackKind.success);
    } else {
      final refreshed = await _load();
      if (!mounted || generation != _scope.value) return;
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
    if (!mounted || generation != _scope.value) return;
    final updated = _records
        .where((item) => _recordKey(item) == key)
        .firstOrNull;
    if (updated != null && _expanded.contains(key)) {
      unawaited(_readDetail(updated));
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasScope = UiUtilitySyncScope.hasScope(context);
    final access = widget.access;
    if (access == null) {
      if (hasScope) UiUtilitySyncScope.publish(context, _syncKey, null);
      return widget.connecting
          ? const LoadingPlaceholder()
          : const UiStatePanel(icon: Icons.block_outlined, title: '此版本暂不支持随手拍');
    }
    final empty = _records.isEmpty;
    final busy = _loading || widget.connecting;
    if (hasScope) {
      UiUtilitySyncScope.publish(
        context,
        _syncKey,
        UiUtilitySyncState(onRefresh: _refresh, busy: busy),
      );
    }
    final showInlineRefresh = !uiIsTouchPlatform(context) && !hasScope;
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
                  onSelected: busy
                      ? null
                      : (_) => _switchKind(RepairKind.repair),
                ),
                ChoiceChip(
                  label: const Text('咨询诉求'),
                  selected: _kind == RepairKind.request,
                  onSelected: busy
                      ? null
                      : (_) => _switchKind(RepairKind.request),
                ),
                ActionChip(
                  avatar: const Icon(Icons.date_range_outlined, size: 18),
                  label: Text(_rangeLabel()),
                  onPressed: busy ? null : _pickRange,
                ),
              ],
            ),
          ),
          if (showInlineRefresh)
            IconButton(
              tooltip: '刷新',
              onPressed: busy ? null : () => _load(),
              icon: const Icon(Icons.refresh),
            ),
        ],
      ),
      if (_error case final error?)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: UiInlineRetry(
            message: empty ? error.message : '刷新失败：${error.message}。以下为上次的记录',
            error: error,
            onRetry: busy ? null : () => _load(),
          ),
        )
      else if (busy && (empty || showInlineRefresh))
        const LoadingPlaceholder(compact: true)
      else if (empty)
        const UiStatePanel(
          compact: true,
          icon: Icons.inbox_outlined,
          title: '暂无记录',
        ),
    ];
    final createButton = ubaaPositionedCreateButton(
      key: const ValueKey('repair-create'),
      tooltip: '新建报修或诉求',
      onPressed: widget.writesEnabled && !busy ? _openCreate : null,
    );
    return Stack(
      children: [
        Positioned.fill(
          child: PullToRefresh(
            enabled: !busy,
            onRefresh: () => _load(),
            child: ListView.builder(
              padding: UbaaTheme.pageInsets(context, top: 8, bottom: 96),
              findChildIndexCallback: (key) {
                if (key is! ValueKey<String>) return null;
                final recordIndex = _records.indexWhere(
                  (record) => _recordKey(record) == key.value,
                );
                if (recordIndex < 0) return null;
                return headers.length + recordIndex;
              },
              itemCount: headers.length + _records.length,
              itemBuilder: (context, index) {
                if (index < headers.length) return headers[index];
                return _recordCard(context, _records[index - headers.length]);
              },
            ),
          ),
        ),
        createButton,
      ],
    );
  }
}
