import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../app/navigation/shell_utility.dart' show UtilityLaunchRequest;
import '../../common/app_links.dart' show uiShowAppLinkFailure;
import '../../common/error_card.dart'
    show UiDiagnosticsScope, uiErrorDetailsAction;
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import '../../shared/app_bar_slot.dart'
    show UiUtilitySyncScope, UiUtilitySyncState;
import '../../shared/loading.dart';
import '../../shared/refresh.dart';
import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import '../../shared/text.dart' show uiFormatYuanCents;
import '../../theme.dart';

const _cardGap = 12.0;
const _wideMetersBreakpoint = 600.0;
const _meterCoverageReasons = {
  'both_meters_not_found',
  'air_conditioning_not_found',
  'lighting_not_found',
  'meter_match_mixed',
  'location_unmatchable',
};
const _meterCoverageSummary =
    '当前电费查询仅覆盖：\n'
    '沙河校区：1～4 号公寓\n'
    '学院路校区：南区 1 / 3 / 5～11 / 20 / 21 号楼，北区 12 / 16 号楼';
const _meterCoverageContribute = '更多宿舍区等待适配中，您也可以提交 PR 贡献。';

bool _showMeterCoverageHint(UiError? error) =>
    error?.diagnostic?.stage == 'meter_match' &&
    _meterCoverageReasons.contains(error?.diagnostic?.reason);

String _unitPrice(int tenThousandths) {
  final cents = uiFormatYuanCents(tenThousandths ~/ 100);
  final remainder = tenThousandths % 100;
  if (remainder == 0) return cents;
  final extra = remainder % 10 == 0
      ? (remainder ~/ 10).toString()
      : remainder.toString().padLeft(2, '0');
  return '$cents$extra';
}

/// 当前账号的宿舍位置与两类电表读数，仅执行只读查询。
class DormitoryView extends StatefulWidget {
  const DormitoryView({
    required this.read,
    this.slot,
    this.store,
    this.scopeKey,
    this.connecting = false,
    this.launchRequest,
    super.key,
  });

  final ReadDormitory? read;
  final ResourceSlot<ReadResult<DormitorySnapshot>>? slot;
  final ResourceStore? store;
  final Object? scopeKey;
  final bool connecting;
  final ValueListenable<UtilityLaunchRequest?>? launchRequest;

  @override
  State<DormitoryView> createState() => _DormitoryViewState();
}

class _DormitoryViewState extends State<DormitoryView> {
  static const _syncKey = 'dormitory';
  ReadResult<DormitorySnapshot>? _result;
  ResourceSlot<ReadResult<DormitorySnapshot>>? _slot;
  UiError? _error;
  bool _loading = false;
  int _revision = 0;
  int _handledLaunchId = 0;
  Future<void>? _pending;

  ResourceSlot<ReadResult<DormitorySnapshot>>? _resolveSlot() =>
      widget.slot ??
      widget.store?.dynamicSlot<ReadResult<DormitorySnapshot>>(
        const DormitoryKey(),
      );

  DateTime Function() _nowReader() =>
      widget.store?.currentTimestamp ?? DateTime.now;

  void _onSlotChanged() {
    if (!mounted) return;
    final slot = _slot;
    if (slot == null || slot.isDisposed) return;
    if (slot.value.data case final data?) {
      if (!identical(data, _result)) {
        setState(() => _result = data);
      }
    }
  }

  void _attachSlot(ResourceSlot<ReadResult<DormitorySnapshot>>? next) {
    if (!identical(_slot, next)) {
      _slot?.removeListener(_onSlotChanged);
      _slot = next;
      _slot?.addListener(_onSlotChanged);
    }
  }

  void _seedFromSlot() {
    final slot = _slot;
    if (slot == null || slot.isDisposed) return;
    if (slot.value.data case final data?) {
      _result = data;
    }
  }

  @override
  void initState() {
    super.initState();
    _attachSlot(_resolveSlot());
    _seedFromSlot();
    final initialLaunch = widget.launchRequest?.value;
    final consumedInitial = initialLaunch != null && initialLaunch.consume();
    final forceFromLaunch = consumedInitial && initialLaunch.forceRefresh;
    if (consumedInitial) _handledLaunchId = initialLaunch.id;
    widget.launchRequest?.addListener(_onLaunchRequest);
    if (widget.read != null && !widget.connecting) {
      final slot = _slot;
      final fresh =
          !forceFromLaunch &&
          slot != null &&
          !slot.isDisposed &&
          slot.value.hasData &&
          !slot.isStale(_nowReader()());
      if (!fresh) {
        _loading = true;
        unawaited(
          _startFetch(
            forceRefresh: forceFromLaunch,
            supersedeInFlight: forceFromLaunch,
          ),
        );
      }
    }
  }

  void _onLaunchRequest() {
    if (!mounted) return;
    final request = widget.launchRequest?.value;
    if (request == null ||
        request.id <= _handledLaunchId ||
        !request.consume()) {
      return;
    }
    _handledLaunchId = request.id;
    if (request.forceRefresh && widget.read != null && !widget.connecting) {
      _pending = null;
      setState(() {
        _loading = true;
        _error = null;
      });
      unawaited(_startFetch(forceRefresh: true, supersedeInFlight: true));
    }
  }

  @override
  void didUpdateWidget(covariant DormitoryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.launchRequest, widget.launchRequest)) {
      oldWidget.launchRequest?.removeListener(_onLaunchRequest);
      widget.launchRequest?.addListener(_onLaunchRequest);
      _onLaunchRequest();
    }
    final slotChanged =
        !identical(oldWidget.slot, widget.slot) ||
        !identical(oldWidget.store, widget.store);
    final scopeChanged = oldWidget.scopeKey != widget.scopeKey;
    final readerChanged = oldWidget.read != widget.read;
    final reconnected = oldWidget.connecting && !widget.connecting;
    if (slotChanged || scopeChanged || readerChanged || reconnected) {
      final sameAccount = widget.scopeKey != null && !scopeChanged;
      _revision++;
      _pending = null;
      if (!sameAccount) _result = null;
      _attachSlot(_resolveSlot());
      if (!sameAccount || slotChanged) _seedFromSlot();
      _error = null;
      if (widget.read != null && !widget.connecting) {
        final slot = _slot;
        final fresh =
            slot != null &&
            !slot.isDisposed &&
            slot.value.hasData &&
            !slot.isStale(_nowReader()());
        if (!fresh) {
          _loading = true;
          unawaited(_startFetch());
        } else {
          _loading = false;
        }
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
    widget.launchRequest?.removeListener(_onLaunchRequest);
    _slot?.removeListener(_onSlotChanged);
    super.dispose();
  }

  /// 下拉、按钮与重试复用同一次进行中的读取，避免重复请求。
  Future<void> _load({bool forceRefresh = true}) {
    if (_pending case final pending?) return pending;
    if (widget.read == null || widget.connecting) return Future.value();
    setState(() {
      _loading = true;
      _error = null;
    });
    return _startFetch(forceRefresh: forceRefresh);
  }

  Future<void> _startFetch({
    bool forceRefresh = false,
    bool supersedeInFlight = false,
  }) {
    late final Future<void> task;
    task =
        _fetch(
          forceRefresh: forceRefresh,
          supersedeInFlight: supersedeInFlight,
        ).whenComplete(() {
          if (identical(_pending, task)) _pending = null;
        });
    return _pending = task;
  }

  Future<void> _fetch({
    bool forceRefresh = false,
    bool supersedeInFlight = false,
  }) async {
    final read = widget.read;
    if (read == null || widget.connecting) return;
    final revision = ++_revision;
    bool current() => mounted && revision == _revision;
    try {
      final slot = _slot;
      final store = widget.store;
      if (store != null && store.activeBridgeClient != null) {
        await store.refreshDynamicSlot<ReadResult<DormitorySnapshot>>(
          const DormitoryKey(),
          userInitiated: forceRefresh,
          forceRefresh: forceRefresh,
          supersedeInFlight: supersedeInFlight,
        );
        if (!current()) return;
        final activeSlot = _slot;
        if (activeSlot?.value.issue case final issue?) {
          setState(() => _error = issue);
        } else {
          setState(() {
            _result = activeSlot?.value.data;
            _error = null;
          });
        }
      } else if (slot != null && !slot.isDisposed) {
        final now = store?.currentTimestamp ?? DateTime.now;
        await slot.load(
          fetcher: (_) => read(),
          userInitiated: forceRefresh,
          now: now,
          forceRefresh: forceRefresh,
          supersedeInFlight: supersedeInFlight,
        );
        if (!current()) return;
        if (slot.value.issue case final issue?) {
          setState(() => _error = issue);
        } else {
          setState(() {
            _result = slot.value.data;
            _error = null;
          });
        }
      } else {
        final result = await read();
        if (!current()) return;
        setState(() {
          _result = result;
          _error = null;
        });
      }
    } on Object catch (error) {
      if (!current()) return;
      setState(
        () => _error = error is UiError
            ? error
            : const UiError(
                code: UbaaErrorCode.internalError,
                title: '宿舍查询失败',
                message: '读取失败，请稍后重试',
              ),
      );
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasScope = UiUtilitySyncScope.hasScope(context);
    if (widget.read == null) {
      if (hasScope) UiUtilitySyncScope.publish(context, _syncKey, null);
      return const UiStatePanel(
        icon: Icons.block_outlined,
        title: '当前账号未提供宿舍查询服务',
      );
    }
    if (hasScope) {
      UiUtilitySyncScope.publish(
        context,
        _syncKey,
        UiUtilitySyncState(
          onRefresh: _load,
          busy: _loading || widget.connecting,
          updatedAt: _result?.evidence?.fetchedAt,
        ),
      );
    }
    final result = _result;
    final snapshot = result?.data;
    if (snapshot == null && (_loading || widget.connecting)) {
      return const LoadingPlaceholder();
    }
    if (snapshot == null && _error != null) {
      return PullToRefresh(
        onRefresh: _load,
        enabled: !_loading && !widget.connecting,
        child: RefreshViewport(
          child: UiStatePanel(
            icon: Icons.error_outline,
            title: _error!.title,
            detail: _error!.message,
            action: '重试',
            actionIcon: Icons.refresh,
            onAction: _load,
            error: _error,
          ),
        ),
      );
    }
    final showInlineRefresh = !uiIsTouchPlatform(context) && !hasScope;
    final colors = Theme.of(context).colorScheme;
    final body = PullToRefresh(
      onRefresh: _load,
      enabled: !_loading && !widget.connecting,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: UbaaTheme.pageInsets(context, top: 12),
        children: [
          if (_loading && !hasScope)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: ClipRRect(
                borderRadius: BorderRadius.all(Radius.circular(999)),
                child: LinearProgressIndicator(minHeight: 2.5),
              ),
            ),
          if (showInlineRefresh) ...[
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                tooltip: '刷新',
                onPressed: _loading || widget.connecting ? null : _load,
                icon: const Icon(Icons.refresh),
              ),
            ),
            const SizedBox(height: 4),
          ],
          if (_error case final error?) ...[
            UiInlineRetry(
              message: '刷新失败：${error.message}。以下为上次的读数',
              error: error,
              onRetry: _loading || widget.connecting ? null : _load,
            ),
            const SizedBox(height: _cardGap),
          ],
          if (snapshot != null) ...[
            _DormitoryCard(info: snapshot.dormitory),
            if (snapshot.meters.isNotEmpty) ...[
              const SizedBox(height: _cardGap),
              _MeterGrid(meters: snapshot.meters),
            ],
            if (snapshot.meterNotice case final notice?) ...[
              const SizedBox(height: _cardGap),
              _MeterNoticeCard(notice: notice, error: result?.partialError),
            ],
            const SizedBox(height: _cardGap),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '参考金额按剩余电量 × 电价估算，不代表独立账户现金余额。读数以学校系统为准。',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
              ),
            ),
          ],
        ],
      ),
    );
    final slot = _slot;
    return slot == null
        ? body
        : SlotVisibilityScope(slots: [slot], child: body);
  }
}

class _MeterGrid extends StatelessWidget {
  const _MeterGrid({required this.meters});
  final List<ElectricityMeter> meters;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide =
          meters.length > 1 && constraints.maxWidth >= _wideMetersBreakpoint;
      if (!wide) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < meters.length; i++) ...[
              if (i > 0) const SizedBox(height: _cardGap),
              _MeterCard(meter: meters[i]),
            ],
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < meters.length; i += 2) ...[
            if (i > 0) const SizedBox(height: _cardGap),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _MeterCard(meter: meters[i])),
                const SizedBox(width: _cardGap),
                Expanded(
                  child: i + 1 < meters.length
                      ? _MeterCard(meter: meters[i + 1])
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ],
        ],
      );
    },
  );
}

class _CardHeader extends StatelessWidget {
  const _CardHeader({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: colors.primaryContainer,
            borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
          ),
          child: Icon(icon, size: 20, color: colors.onPrimaryContainer),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _FieldItem {
  const _FieldItem({
    required this.label,
    required this.value,
    this.fullWidth = false,
  });

  final String label;
  final String value;
  final bool fullWidth;
}

class _FieldGrid extends StatelessWidget {
  const _FieldGrid({required this.items});
  final List<_FieldItem> items;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final minTwoColWidth = MediaQuery.textScalerOf(context).scale(14) * 18;
      final twoColumns = constraints.maxWidth >= minTwoColWidth;
      final rows = <Widget>[];
      var i = 0;
      while (i < items.length) {
        final item = items[i];
        if (!twoColumns || item.fullWidth) {
          rows.add(_FieldTile(item: item));
          i++;
          continue;
        }
        final next = i + 1 < items.length && !items[i + 1].fullWidth
            ? items[i + 1]
            : null;
        if (next != null) {
          rows.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _FieldTile(item: item)),
                const SizedBox(width: 16),
                Expanded(child: _FieldTile(item: next)),
              ],
            ),
          );
          i += 2;
        } else {
          rows.add(_FieldTile(item: item));
          i++;
        }
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var idx = 0; idx < rows.length; idx++) ...[
            if (idx > 0) const SizedBox(height: 10),
            rows[idx],
          ],
        ],
      );
    },
  );
}

class _FieldTile extends StatelessWidget {
  const _FieldTile({required this.item});
  final _FieldItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          item.label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          item.value,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _DormitoryCard extends StatelessWidget {
  const _DormitoryCard({required this.info});
  final DormitoryInfo info;

  @override
  Widget build(BuildContext context) {
    final dividerColor = Theme.of(
      context,
    ).colorScheme.outlineVariant.withValues(alpha: 0.65);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardHeader(
              icon: Icons.home_outlined,
              title: '${info.building} ${info.room}',
              subtitle: '${info.campus} · ${info.area}',
            ),
            Divider(height: 20, thickness: 1, color: dividerColor),
            _FieldGrid(
              items: [
                _FieldItem(label: '床位', value: info.bed),
                _FieldItem(label: '楼层', value: info.floor),
                _FieldItem(label: '床位编码', value: info.bedCode, fullWidth: true),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MeterCard extends StatelessWidget {
  const _MeterCard({required this.meter});
  final ElectricityMeter meter;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final title = switch (meter.kind) {
      MeterKind.airConditioning => '空调电表',
      MeterKind.lighting => '照明电表',
    };
    final icon = switch (meter.kind) {
      MeterKind.airConditioning => Icons.ac_unit,
      MeterKind.lighting => Icons.lightbulb_outline,
    };
    final remain = meter.remainingKwh == meter.remainingKwh.roundToDouble()
        ? meter.remainingKwh.toStringAsFixed(0)
        : meter.remainingKwh.toStringAsFixed(2);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardHeader(icon: icon, title: title, subtitle: meter.address),
            const SizedBox(height: 12),
            Text(
              '$remain 度',
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '参考金额 ${uiFormatYuanCents(meter.referenceAmountCents)}',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            Divider(
              height: 20,
              thickness: 1,
              color: colors.outlineVariant.withValues(alpha: 0.65),
            ),
            _FieldGrid(
              items: [
                _FieldItem(label: '电表 ID', value: '${meter.id}'),
                _FieldItem(label: '电表号', value: meter.meterNo),
                _FieldItem(
                  label: '电价',
                  value: '${_unitPrice(meter.unitPriceTenThousandths)} / 度',
                ),
                _FieldItem(
                  label: '读数时间',
                  value: meter.readingTime.replaceAll('T', ' '),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MeterNoticeCard extends StatelessWidget {
  const _MeterNoticeCard({required this.notice, this.error});
  final String notice;
  final UiError? error;

  Future<void> _openProject(
    BuildContext context,
    Future<bool> Function(AppLink) open,
  ) async {
    try {
      if (await open(AppLink.project)) return;
    } on Object {
      // 系统浏览器不可用时提供可复制的地址。
    }
    if (context.mounted) await uiShowAppLinkFailure(context, AppLink.project);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final details = uiErrorDetailsAction(context, error);
    final showCoverage = _showMeterCoverageHint(error);
    final openAppLink = showCoverage
        ? UiDiagnosticsScope.of(context)?.openAppLink
        : null;
    final actionStyle = TextButton.styleFrom(
      padding: EdgeInsets.zero,
      minimumSize: const Size(0, 32),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
    );
    return Card(
      color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, size: 20, color: colors.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '电表提示',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    notice,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  if (showCoverage) ...[
                    const SizedBox(height: 8),
                    Text(
                      _meterCoverageSummary,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _meterCoverageContribute,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurface,
                        height: 1.45,
                      ),
                    ),
                  ],
                  if (details != null || openAppLink != null) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        if (details != null)
                          TextButton.icon(
                            style: actionStyle,
                            onPressed: details,
                            icon: const Icon(Icons.info_outline, size: 16),
                            label: const Text('错误详情'),
                          ),
                        if (openAppLink != null)
                          TextButton.icon(
                            style: actionStyle,
                            onPressed: () =>
                                unawaited(_openProject(context, openAppLink)),
                            icon: const Icon(Icons.open_in_new, size: 16),
                            label: const Text('前往 GitHub 贡献'),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
