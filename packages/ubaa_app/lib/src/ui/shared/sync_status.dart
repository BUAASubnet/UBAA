import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart' show SyncActivity;
import 'loading.dart' show UiBodyLoadingScope, UiBodyLoadingTracker;

/// 触屏平台用下拉刷新；鸿蒙版 Flutter 的平台枚举值为 `ohos`，官方 SDK 没有该常量，按名称识别。
bool uiIsTouchPlatform(BuildContext context) =>
    uiIsTouchPlatformName(Theme.of(context).platform.name) ||
    defaultTargetPlatform.name == 'ohos';

/// 按平台名称兼容官方 SDK 与 OHOS fork 的枚举。
bool uiIsTouchPlatformName(String platform) =>
    platform == 'iOS' || platform == 'android' || platform == 'ohos';

/// 标题栏右侧的统一刷新状态：仅在首次加载或用户主动刷新时上报给面板顶部的线性进度条；
/// 后台静默重验证 (`silentRevalidating`) 不打扰界面；内容较旧时显示“更新于”时间，刚更新过则留空。
class UiSyncStatus extends StatefulWidget {
  const UiSyncStatus({
    super.key,
    this.activity,
    this.busy = false,
    this.updatedAt,
    this.notice,
    this.onShowDetails,
    this.onRefresh,
    this.refreshTooltip = '刷新',
    this.minShowDuration = const Duration(milliseconds: 600),
    this.cooldown = const Duration(milliseconds: 500),
  });

  final SyncActivity? activity;
  final bool busy;
  final DateTime? updatedAt;

  /// 部分失败或缓存状态优先于时间显示，读取时间保留在提示中。
  final String? notice;
  final VoidCallback? onShowDetails;

  /// 为空时不显示刷新按钮（触屏端或当前页面不可刷新）。
  final Future<void> Function()? onRefresh;
  final String refreshTooltip;
  final Duration minShowDuration;
  final Duration cooldown;

  @override
  State<UiSyncStatus> createState() => _UiSyncStatusState();
}

class _UiSyncStatusState extends State<UiSyncStatus> {
  static const _showDelay = Duration(milliseconds: 400);
  static const _firstShowDelay = Duration(milliseconds: 150);

  /// 刚更新过的内容不显示时间；超过这段时间才提示“更新于”。
  static const _staleAfter = Duration(minutes: 10);

  Timer? _delayTimer;
  Timer? _minShowTimer;
  Timer? _cooldownTimer;
  bool _showBusy = false;
  bool _minShowElapsed = true;
  bool _manual = false;
  bool _tickerEnabled = true;
  UiBodyLoadingTracker? _bodyTracker;

  bool get _bodyLoading => _bodyTracker?.hasActive ?? false;

  bool get _wantsSpinner {
    if (_bodyLoading) return false;
    if (_manual) return true;
    if (widget.activity case final activity?) {
      return activity == SyncActivity.initialLoading ||
          activity == SyncActivity.userRefreshing;
    }
    return widget.busy;
  }

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tracker = UiBodyLoadingScope.maybeOf(context);
    if (tracker != _bodyTracker) {
      _bodyTracker?.setHeaderBusy(this, false);
      _bodyTracker?.removeListener(_onBodyLoadingChanged);
      _bodyTracker = tracker;
      _bodyTracker?.addListener(_onBodyLoadingChanged);
    }
    final enabled = TickerMode.valuesOf(context).enabled;
    if (enabled != _tickerEnabled) {
      _tickerEnabled = enabled;
    }
    _sync();
  }

  void _onBodyLoadingChanged() {
    if (!mounted) return;
    setState(_sync);
  }

  @override
  void didUpdateWidget(covariant UiSyncStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    if (!_tickerEnabled) {
      _delayTimer?.cancel();
      _delayTimer = null;
      _minShowTimer?.cancel();
      _minShowTimer = null;
      _cooldownTimer?.cancel();
      _cooldownTimer = null;
      _showBusy = false;
      _minShowElapsed = true;
      return;
    }
    if (_bodyLoading) {
      _delayTimer?.cancel();
      _delayTimer = null;
      _minShowTimer?.cancel();
      _minShowTimer = null;
      _showBusy = false;
      _minShowElapsed = true;
      return;
    }
    if (!_wantsSpinner) {
      _delayTimer?.cancel();
      _delayTimer = null;
      if (_showBusy && _minShowElapsed) {
        _hideBusy();
      }
      return;
    }
    if (_showBusy) return;
    if (_cooldownTimer != null) return;
    if (_delayTimer != null) return;
    _delayTimer = Timer(
      widget.updatedAt == null ? _firstShowDelay : _showDelay,
      () {
        _delayTimer = null;
        if (mounted && _wantsSpinner && _tickerEnabled) {
          setState(_startShowing);
        }
      },
    );
  }

  void _startShowing() {
    _showBusy = true;
    _minShowElapsed = false;
    _minShowTimer?.cancel();
    _minShowTimer = Timer(widget.minShowDuration, () {
      _minShowTimer = null;
      _minShowElapsed = true;
      if (mounted && _showBusy && !_wantsSpinner) {
        setState(_hideBusy);
      }
    });
  }

  void _hideBusy() {
    _showBusy = false;
    _minShowElapsed = true;
    _cooldownTimer?.cancel();
    _cooldownTimer = Timer(widget.cooldown, () {
      _cooldownTimer = null;
      if (mounted && _wantsSpinner && _tickerEnabled) {
        setState(_sync);
      }
    });
  }

  Future<void> _refresh() async {
    final refresh = widget.onRefresh;
    if (refresh == null || _manual) return;
    setState(() {
      _manual = true;
      _delayTimer?.cancel();
      _delayTimer = null;
      _cooldownTimer?.cancel();
      _cooldownTimer = null;
      if (!_showBusy) {
        _startShowing();
      } else {
        _minShowElapsed = false;
        _minShowTimer?.cancel();
        _minShowTimer = Timer(widget.minShowDuration, () {
          _minShowTimer = null;
          _minShowElapsed = true;
          if (mounted && _showBusy && !_wantsSpinner) {
            setState(_hideBusy);
          }
        });
      }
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
    _bodyTracker?.setHeaderBusy(this, false);
    _bodyTracker?.removeListener(_onBodyLoadingChanged);
    _delayTimer?.cancel();
    _minShowTimer?.cancel();
    _cooldownTimer?.cancel();
    super.dispose();
  }

  static String _format(DateTime time) => uiFormatSyncTime(time);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    final style = theme.textTheme.labelMedium?.copyWith(color: color);
    final updatedAt = widget.updatedAt;
    final isBusy =
        _showBusy &&
        !_bodyLoading &&
        _tickerEnabled &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    _bodyTracker?.setHeaderBusy(this, isBusy);
    final Widget label;
    if (isBusy) {
      // 有面板宿主时统一由标题栏下沿的线性进度条展示，不再在右上角转圈；
      // 独立挂载无面板宿主时退回紧凑线性进度条。
      label = _bodyTracker != null
          ? const SizedBox.shrink(key: ValueKey('sync-busy'))
          : SizedBox(
              key: const ValueKey('sync-busy'),
              width: 48,
              child: LinearProgressIndicator(
                minHeight: 3,
                borderRadius: BorderRadius.circular(999),
              ),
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
        widget.activity != SyncActivity.silentRevalidating &&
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
          onPressed: _manual || widget.busy ? null : _refresh,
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
