import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/detail_fields.dart';
import '../../common/state_panel.dart';
import '../../shared/loading.dart';
import '../../shared/refresh.dart';
import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import '../../theme.dart';

final _thousandsPattern = RegExp(r'\B(?=(\d{3})+$)');

/// 将整数分格式化为人民币展示金额，保留符号与千分位。
String dormitoryYuan(int cents) {
  final negative = cents < 0;
  final abs = cents.abs();
  final whole = (abs ~/ 100).toString().replaceAllMapped(
    _thousandsPattern,
    (_) => ',',
  );
  final fraction = (abs % 100).toString().padLeft(2, '0');
  return '${negative ? '-' : ''}¥$whole.$fraction';
}

String _unitPrice(int tenThousandths) {
  final cents = dormitoryYuan(tenThousandths ~/ 100);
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
    this.scopeKey,
    this.connecting = false,
    super.key,
  });

  final ReadDormitory? read;
  final Object? scopeKey;
  final bool connecting;

  @override
  State<DormitoryView> createState() => _DormitoryViewState();
}

class _DormitoryViewState extends State<DormitoryView> {
  DormitorySnapshot? _snapshot;
  UiError? _error;
  bool _loading = false;
  int _revision = 0;
  Future<void>? _pending;

  @override
  void initState() {
    super.initState();
    if (widget.read != null && !widget.connecting) {
      _loading = true;
      unawaited(_startFetch());
    }
  }

  @override
  void didUpdateWidget(covariant DormitoryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final scopeChanged = oldWidget.scopeKey != widget.scopeKey;
    final readerChanged = oldWidget.read != widget.read;
    final reconnected = oldWidget.connecting && !widget.connecting;
    if (scopeChanged || readerChanged || reconnected) {
      final sameAccount = widget.scopeKey != null && !scopeChanged;
      _revision++;
      _pending = null;
      if (!sameAccount) _snapshot = null;
      _error = null;
      if (widget.read != null && !widget.connecting) {
        _loading = true;
        unawaited(_startFetch());
      } else {
        _loading = false;
      }
    }
  }

  @override
  void dispose() {
    _revision++;
    super.dispose();
  }

  /// 下拉、按钮与重试复用同一次进行中的读取，避免重复请求。
  Future<void> _load() {
    if (_pending case final pending?) return pending;
    if (widget.read == null || widget.connecting) return Future.value();
    setState(() {
      _loading = true;
      _error = null;
    });
    return _startFetch();
  }

  Future<void> _startFetch() {
    late final Future<void> task;
    task = _fetch().whenComplete(() {
      if (identical(_pending, task)) _pending = null;
    });
    return _pending = task;
  }

  Future<void> _fetch() async {
    final read = widget.read;
    if (read == null || widget.connecting) return;
    final revision = ++_revision;
    bool current() => mounted && revision == _revision;
    try {
      final result = await read();
      if (!current()) return;
      setState(() {
        _snapshot = result;
        _error = null;
      });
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
    if (widget.read == null) {
      return const UiStatePanel(
        icon: Icons.block_outlined,
        title: '当前账号未提供宿舍查询服务',
      );
    }
    final snapshot = _snapshot;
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
    final desktop = !uiIsTouchPlatform(context);
    return PullToRefresh(
      onRefresh: _load,
      enabled: !_loading && !widget.connecting,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: UbaaTheme.pageInsets(context, top: 8),
        children: [
          if (_loading) const LinearProgressIndicator(),
          if (desktop)
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                tooltip: '刷新',
                onPressed: _loading || widget.connecting ? null : _load,
                icon: _loading
                    ? const LoadingGlyph()
                    : const Icon(Icons.refresh),
              ),
            ),
          if (_error case final error?) ...[
            UiInlineRetry(
              message: '刷新失败：${error.message}。以下为上次的读数',
              error: error,
              onRetry: _loading || widget.connecting ? null : _load,
            ),
            const SizedBox(height: 8),
          ],
          if (snapshot != null) ...[
            _DormitoryCard(info: snapshot.dormitory),
            for (final meter in snapshot.meters) _MeterCard(meter: meter),
            if (snapshot.meterNotice case final notice?)
              Card(
                child: ListTile(
                  leading: Icon(
                    Icons.info_outline,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  title: const Text('电表提示'),
                  subtitle: Text(notice),
                ),
              ),
            const SizedBox(height: 8),
            Text(
              '参考金额按剩余电量 × 电价估算，不代表独立账户现金余额。读数以学校系统为准。',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DormitoryCard extends StatelessWidget {
  const _DormitoryCard({required this.info});
  final DormitoryInfo info;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.home_outlined),
            title: Text('${info.building} ${info.room}'),
            subtitle: Text('${info.campus} · ${info.area}'),
          ),
          DetailField(label: '床位', value: info.bed),
          DetailField(label: '楼层', value: info.floor),
          DetailField(label: '床位编码', value: info.bedCode),
        ],
      ),
    ),
  );
}

class _MeterCard extends StatelessWidget {
  const _MeterCard({required this.meter});
  final ElectricityMeter meter;

  @override
  Widget build(BuildContext context) {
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
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(icon),
              title: Text(title),
              subtitle: Text(meter.address),
            ),
            Text(
              '$remain 度',
              style: Theme.of(context).textTheme.headlineMedium,
            ),
            const SizedBox(height: 4),
            Text('参考金额 ${dormitoryYuan(meter.referenceAmountCents)}'),
            const SizedBox(height: 12),
            DetailField(label: '电表 ID', value: '${meter.id}'),
            DetailField(label: '电表号', value: meter.meterNo),
            DetailField(
              label: '电价',
              value: '${_unitPrice(meter.unitPriceTenThousandths)} / 度',
            ),
            DetailField(
              label: '读数时间',
              value: meter.readingTime.replaceAll('T', ' '),
            ),
          ],
        ),
      ),
    );
  }
}
