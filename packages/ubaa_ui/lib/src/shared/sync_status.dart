import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'loading.dart' show LoadingGlyph;

/// 触屏平台用下拉刷新；鸿蒙版 Flutter 的平台枚举值为 `ohos`，官方 SDK 没有该常量，按名称识别。
bool uiIsTouchPlatform(BuildContext context) =>
    uiIsTouchPlatformName(Theme.of(context).platform.name) ||
    defaultTargetPlatform.name == 'ohos';

/// 按平台名称兼容官方 SDK 与 OHOS fork 的枚举。
bool uiIsTouchPlatformName(String platform) =>
    platform == 'iOS' || platform == 'android' || platform == 'ohos';

/// 标题栏右侧的统一刷新状态：刷新时转圈并显示“更新中”；内容较旧时显示“更新于”时间，刚更新过则留空。
///
/// 页面内容区不再显示刷新转圈。已有更新时间时，短暂的刷新（如会话恢复）在 [_showDelay]
/// 内结束时不显示，避免与时间文字来回闪烁；首次读取没有时间可显示，只等 [_firstShowDelay]。桌面端另有刷新按钮，触屏端用下拉刷新。
class UiSyncStatus extends StatefulWidget {
  const UiSyncStatus({
    super.key,
    required this.busy,
    this.updatedAt,
    this.notice,
    this.onShowDetails,
    this.onRefresh,
    this.refreshTooltip = '刷新',
  });

  final bool busy;
  final DateTime? updatedAt;

  /// 部分失败或缓存状态优先于时间显示，读取时间保留在提示中。
  final String? notice;
  final VoidCallback? onShowDetails;

  /// 为空时不显示刷新按钮（触屏端或当前页面不可刷新）。
  final Future<void> Function()? onRefresh;
  final String refreshTooltip;

  @override
  State<UiSyncStatus> createState() => _UiSyncStatusState();
}

class _UiSyncStatusState extends State<UiSyncStatus> {
  static const _showDelay = Duration(milliseconds: 400);
  static const _firstShowDelay = Duration(milliseconds: 150);

  /// 刚更新过的内容不显示时间；超过这段时间才提示“更新于”。
  static const _staleAfter = Duration(minutes: 10);

  Timer? _timer;
  bool _showBusy = false;
  bool _manual = false;
  bool _tickerEnabled = true;

  bool get _busy => widget.busy || _manual;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    if (enabled != _tickerEnabled) {
      _tickerEnabled = enabled;
      _sync();
    }
  }

  @override
  void didUpdateWidget(covariant UiSyncStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    if (!_busy || !_tickerEnabled) {
      _timer?.cancel();
      _timer = null;
      _showBusy = false;
      return;
    }
    if (_showBusy || _timer != null) return;
    // 首次读取右上角原本是空的，只需略过缓存秒开的情况；已有时间时等待更久，避免与时间文字来回闪烁。
    _timer = Timer(widget.updatedAt == null ? _firstShowDelay : _showDelay, () {
      _timer = null;
      if (mounted && _busy) setState(() => _showBusy = true);
    });
  }

  Future<void> _refresh() async {
    final refresh = widget.onRefresh;
    // 只拦截本按钮发起的刷新；页面自身刷新时重复请求由调用方合并。
    if (refresh == null || _manual) return;
    setState(() {
      _manual = true;
      // 用户主动点按时立即反馈，不等待延迟。
      _timer?.cancel();
      _timer = null;
      _showBusy = true;
    });
    try {
      await refresh();
    } finally {
      if (mounted) {
        setState(() {
          _manual = false;
          _sync();
        });
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static String _format(DateTime time) => uiFormatSyncTime(time);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    final style = theme.textTheme.labelMedium?.copyWith(color: color);
    final updatedAt = widget.updatedAt;
    final Widget label;
    // 登录或筛选面板覆盖当前路由、或子树离屏（TickerMode 关闭）时暂停不可见的忙碌动画。
    if (_showBusy &&
        _tickerEnabled &&
        (ModalRoute.of(context)?.isCurrent ?? true)) {
      label = Row(
        key: const ValueKey('sync-busy'),
        mainAxisSize: MainAxisSize.min,
        children: [
          LoadingGlyph(dimension: 14, color: color),
          const SizedBox(width: 6),
          Text('更新中', style: style),
        ],
      );
    } else if (widget.notice case final notice?) {
      label = Tooltip(
        message: updatedAt == null || notice.startsWith('更新于 ')
            ? notice
            : '$notice\n最近取得数据：${_format(updatedAt)}',
        child: GestureDetector(
          onTap: widget.onShowDetails,
          child: Text(notice, style: style),
        ),
      );
    } else if (updatedAt != null &&
        clock.now().difference(updatedAt) >= _staleAfter) {
      label = GestureDetector(
        onTap: widget.onShowDetails,
        child: Text(
          '更新于 ${_format(updatedAt)}',
          key: ValueKey(updatedAt),
          style: style,
        ),
      );
    } else {
      label = const SizedBox.shrink(key: ValueKey('sync-none'));
    }
    // 状态是次要信息：大字号下限制放大倍数，把标题栏宽度留给页面标题。
    final status = MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Semantics(liveRegion: true, child: label),
    );
    if (widget.onRefresh == null) {
      return Padding(padding: const EdgeInsets.only(right: 12), child: status);
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        status,
        IconButton(
          key: const ValueKey('sync-refresh'),
          tooltip: widget.refreshTooltip,
          onPressed: _manual ? null : _refresh,
          icon: const Icon(Icons.refresh),
        ),
      ],
    );
  }
}

/// 格式化同步时间标签：当天显示 `HH:mm`，跨天显示 `M月D日 HH:mm`。
String uiFormatSyncTime(DateTime time, {DateTime? now}) {
  final local = time.toLocal();
  final ref = (now ?? clock.now()).toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  final label = '${two(local.hour)}:${two(local.minute)}';
  final sameDay =
      local.year == ref.year &&
      local.month == ref.month &&
      local.day == ref.day;
  return sameDay ? label : '${local.month}月${local.day}日 $label';
}

/// 多个独立来源共同展示时，取最早的有效更新时间。
DateTime? uiOldestUpdate(Iterable<DateTime?> times) {
  DateTime? result;
  for (final time in times) {
    if (time != null && (result == null || time.isBefore(result))) {
      result = time;
    }
  }
  return result;
}
