import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:ubaa_app/src/ui/theme.dart';

/// 追踪当前面板正文区活跃的 [LoadingPlaceholder] 数量与顶栏同步进度，
/// 统一由面板顶部线性进度条呈现，避免正文进度条与顶栏进度同时出现。
class UiBodyLoadingTracker extends ChangeNotifier {
  int _count = 0;
  bool _active = false;
  final Set<Object> _headerTokens = <Object>{};
  bool _headerActive = false;
  bool _scheduled = false;
  bool _disposed = false;

  bool get hasActive => _count > 0;

  /// 正文没有线性占位条且同步处于忙碌时，在标题栏下沿显示统一的线性进度条。
  bool get showTopProgressBar => _headerActive && !_active;

  void _increment() {
    _count++;
    _scheduleSync();
  }

  void _decrement() {
    if (_count > 0) _count--;
    _scheduleSync();
  }

  void setHeaderBusy(Object token, bool busy) {
    final changed = busy
        ? _headerTokens.add(token)
        : _headerTokens.remove(token);
    if (changed) _scheduleSync();
  }

  void _scheduleSync() {
    final nextBody = _count > 0;
    final nextHeader = _headerTokens.isNotEmpty;
    if (_disposed ||
        _scheduled ||
        (nextBody == _active && nextHeader == _headerActive)) {
      return;
    }
    _scheduled = true;
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        _scheduled = false;
        if (_disposed) return;
        final body = _count > 0;
        final header = _headerTokens.isNotEmpty;
        if (body == _active && header == _headerActive) return;
        _active = body;
        _headerActive = header;
        notifyListeners();
      })
      ..ensureVisualUpdate();
  }

  @override
  void dispose() {
    _disposed = true;
    _headerTokens.clear();
    super.dispose();
  }
}

/// 向面板内的顶栏与正文共享 [UiBodyLoadingTracker]。
class UiBodyLoadingScope extends InheritedWidget {
  const UiBodyLoadingScope({
    super.key,
    required this.tracker,
    required super.child,
  });

  final UiBodyLoadingTracker tracker;

  static UiBodyLoadingTracker? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<UiBodyLoadingScope>()?.tracker;

  @override
  bool updateShouldNotify(UiBodyLoadingScope oldWidget) =>
      tracker != oldWidget.tracker;
}

/// 小型读取指示器；默认居中并保持在常规字号缩放范围内，避免在紧凑区域内撑破布局。
class LoadingGlyph extends StatelessWidget {
  const LoadingGlyph({super.key, this.dimension = 18, this.color});
  final double dimension;
  final Color? color;
  @override
  Widget build(BuildContext context) => Center(
    widthFactor: 1,
    heightFactor: 1,
    child: SizedBox.square(
      dimension: dimension,
      child: CircularProgressIndicator(strokeWidth: 2, color: color),
    ),
  );
}

/// 首次读取的线性进度条占位。
class LoadingPlaceholder extends StatefulWidget {
  const LoadingPlaceholder({this.compact = false, this.padding, super.key});
  final bool compact;
  final EdgeInsetsGeometry? padding;

  @override
  State<LoadingPlaceholder> createState() => _LoadingPlaceholderState();
}

class _LoadingPlaceholderState extends State<LoadingPlaceholder> {
  UiBodyLoadingTracker? _tracker;
  bool _registered = false;

  void _updateRegistration(UiBodyLoadingTracker? nextTracker, bool active) {
    if (_registered && (!active || nextTracker != _tracker)) {
      _tracker?._decrement();
      _registered = false;
    }
    _tracker = nextTracker;
    if (active && nextTracker != null && !_registered) {
      nextTracker._increment();
      _registered = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateRegistration(
      UiBodyLoadingScope.maybeOf(context),
      TickerMode.valuesOf(context).enabled,
    );
  }

  @override
  void dispose() {
    _updateRegistration(null, false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final bar = SizedBox(
      height: 4,
      width: double.infinity,
      child: LinearProgressIndicator(
        minHeight: 4,
        borderRadius: BorderRadius.circular(999),
        backgroundColor: colors.surfaceContainerHighest,
      ),
    );
    final padded = Padding(
      padding:
          widget.padding ??
          (widget.compact
              ? const EdgeInsets.symmetric(vertical: 12)
              : UbaaTheme.pageInsets(context, top: 8, bottom: 16)),
      child: bar,
    );
    return Semantics(
      label: '正在加载',
      excludeSemantics: true,
      // 整页占位在有界高度下自动占满约束高度并贴顶，即便被外层误包 Center 也不会居中；
      // 在 ListView/Column 等无界高度或 compact 模式下则自动收缩至自身高度，且原生支持固有尺寸计算。
      child: Align(
        alignment: Alignment.topCenter,
        heightFactor: widget.compact ? 1 : null,
        child: padded,
      ),
    );
  }
}
