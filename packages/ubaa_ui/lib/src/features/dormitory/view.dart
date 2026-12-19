import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../common/detail_fields.dart';
import '../../theme.dart';

String dormitoryYuan(int cents) {
  final whole = cents ~/ 100;
  final fraction = (cents % 100).toString().padLeft(2, '0');
  return '¥$whole.$fraction';
}

/// 当前账号的宿舍与两类电表读数，仅执行只读查询。
class DormitoryView extends StatefulWidget {
  const DormitoryView({
    required this.service,
    this.scopeKey,
    this.connecting = false,
    super.key,
  });

  final DormitoryService? service;
  final Object? scopeKey;
  final bool connecting;

  @override
  State<DormitoryView> createState() => _DormitoryViewState();
}

class _DormitoryViewState extends State<DormitoryView> {
  DormitorySnapshot? _snapshot;
  String? _error;
  bool _loading = false;
  int _revision = 0;
  Future<void>? _pending;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant DormitoryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service) ||
        oldWidget.scopeKey != widget.scopeKey ||
        (oldWidget.connecting && !widget.connecting)) {
      _revision++;
      _pending = null;
      _snapshot = null;
      _error = null;
      _loading = false;
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _revision++;
    super.dispose();
  }

  Future<void> _load() {
    if (_pending case final pending?) return pending;
    late final Future<void> read;
    read = _fetch().whenComplete(() {
      if (identical(_pending, read)) _pending = null;
    });
    return _pending = read;
  }

  Future<void> _fetch() async {
    final service = widget.service;
    if (service == null) {
      setState(() => _error = '当前账号未提供宿舍查询服务');
      return;
    }
    if (widget.connecting) return;
    final revision = ++_revision;
    bool current() => mounted && revision == _revision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await service.refresh();
      if (!current()) return;
      setState(() => _snapshot = result);
    } on Object catch (error) {
      if (!current()) return;
      setState(() => _error = error is UiError ? error.message : '读取失败，请稍后重试');
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    if (snapshot == null && _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: UbaaTheme.pageInsets(context, top: 8),
        children: [
          if (_loading) const LinearProgressIndicator(),
          if (_error case final error?)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _loading ? null : _load,
                      icon: const Icon(Icons.refresh),
                      label: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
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
                  title: const Text('电表匹配提示'),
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
              value: '${dormitoryYuan(meter.unitPriceCents)} / 度',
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
