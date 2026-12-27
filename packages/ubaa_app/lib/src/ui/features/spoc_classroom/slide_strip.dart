import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:ubaa_app/domain.dart';

import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import 'classroom_format.dart' show mediaClock;
import 'classroom_panels.dart' show ClassroomLoad;

/// PPT 缩略图条：横向排列，当前页高亮并随播放滚动；点击跳到该页出现的时刻。
///
/// 无 PPT 或读取失败时整条收起，不占位置（PPT 是辅助信息，不阻塞播放）。
class ClassroomSlideStrip extends StatefulWidget {
  const ClassroomSlideStrip({
    super.key,
    required this.load,
    required this.position,
    required this.onSeek,
  });
  final ClassroomLoad<ClassroomSlides> load;
  final ValueListenable<Duration> position;
  final void Function(Duration) onSeek;

  @override
  State<ClassroomSlideStrip> createState() => _ClassroomSlideStripState();
}

class _ClassroomSlideStripState extends State<ClassroomSlideStrip> {
  static const _thumbWidth = 96.0, _gap = 8.0;
  final _scroll = ScrollController();
  int? _current;
  bool _follow = true;

  @override
  void initState() {
    super.initState();
    widget.load.ensure();
    widget.position.addListener(_onPosition);
    widget.load.state.addListener(_onPosition);
  }

  @override
  void dispose() {
    widget.position.removeListener(_onPosition);
    widget.load.state.removeListener(_onPosition);
    _scroll.dispose();
    super.dispose();
  }

  List<ClassroomSlide> get _slides =>
      widget.load.state.value.data?.slides ?? const [];

  void _onPosition() {
    final slides = _slides;
    final ms = widget.position.value.inMilliseconds;
    int? index;
    for (var i = 0; i < slides.length; i++) {
      if (slides[i].offsetMs <= ms) {
        index = i;
      } else {
        break;
      }
    }
    if (index == _current) return;
    setState(() => _current = index);
    if (_follow && index != null && _scroll.hasClients) {
      final viewport = _scroll.position.viewportDimension;
      final target =
          (index * (_thumbWidth + _gap)) - (viewport - _thumbWidth) / 2;
      _scroll.animateTo(
        target.clamp(0, _scroll.position.maxScrollExtent),
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  void _stepScroll(double delta) {
    if (!_scroll.hasClients) return;
    _follow = false;
    final target = (_scroll.offset + delta).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.load.state,
    builder: (context, snapshot, _) {
      final slides = snapshot.data?.slides ?? const <ClassroomSlide>[];
      if (slides.isEmpty) return const SizedBox.shrink();
      final colors = Theme.of(context).colorScheme;
      final isTouch = uiIsTouchPlatform(context);
      final labelHeight = MediaQuery.textScalerOf(context).scale(20);
      final stripHeight = 54 + 4 + labelHeight + 16;
      final list = Listener(
        onPointerSignal: (event) {
          if (event is PointerScrollEvent &&
              event.scrollDelta.dy != 0 &&
              _scroll.hasClients) {
            _follow = false;
            final next = (_scroll.offset + event.scrollDelta.dy).clamp(
              0.0,
              _scroll.position.maxScrollExtent,
            );
            _scroll.jumpTo(next);
          }
        },
        child: NotificationListener<UserScrollNotification>(
          onNotification: (notification) {
            if (notification.direction != ScrollDirection.idle) {
              _follow = false;
            }
            return false;
          },
          child: ListView.separated(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(
              horizontal: isTouch ? 12 : 4,
              vertical: 8,
            ),
            itemCount: slides.length,
            separatorBuilder: (_, _) => const SizedBox(width: _gap),
            itemBuilder: (context, i) {
              final slide = slides[i];
              final active = i == _current;
              return Tooltip(
                message:
                    '第 ${i + 1} 页 · ${mediaClock(Duration(milliseconds: slide.offsetMs))}',
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    _follow = true;
                    widget.onSeek(Duration(milliseconds: slide.offsetMs));
                  },
                  child: SizedBox(
                    width: _thumbWidth,
                    child: Column(
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          height: 54,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: active
                                  ? colors.primary
                                  : colors.outlineVariant,
                              width: active ? 2 : 1,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Image.network(
                            slide.thumbUrl,
                            fit: BoxFit.cover,
                            width: _thumbWidth,
                            cacheWidth: 192,
                            errorBuilder: (_, _, _) => ColoredBox(
                              color: colors.surfaceContainerHighest,
                              child: Icon(
                                Icons.image_not_supported_outlined,
                                size: 18,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          mediaClock(Duration(milliseconds: slide.offsetMs)),
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                fontSize: 13,
                                color: active
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      if (isTouch) {
        return SizedBox(height: stripHeight, child: list);
      }
      const step = (_thumbWidth + _gap) * 2.5;
      return SizedBox(
        height: stripHeight,
        child: Row(
          children: [
            IconButton(
              tooltip: '向前翻页',
              visualDensity: VisualDensity.compact,
              onPressed: () => _stepScroll(-step),
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(child: list),
            IconButton(
              tooltip: '向后翻页',
              visualDensity: VisualDensity.compact,
              onPressed: () => _stepScroll(step),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
      );
    },
  );
}
