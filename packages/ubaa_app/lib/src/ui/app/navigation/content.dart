import 'package:flutter/material.dart';
import '../../shared/loading.dart'
    show UiBodyLoadingScope, UiBodyLoadingTracker;
import '../../shared/scroll_gutters.dart' show ScrollGutters;

Widget uiShellPane({
  required double maxWidth,
  required bool wide,
  required Widget? header,
  required Widget body,
  Key? key,
}) => _UiShellPane(
  key: key,
  maxWidth: maxWidth,
  wide: wide,
  header: header,
  body: body,
);

class _UiShellPane extends StatefulWidget {
  const _UiShellPane({
    super.key,
    required this.maxWidth,
    required this.wide,
    required this.header,
    required this.body,
  });

  final double maxWidth;
  final bool wide;
  final Widget? header;
  final Widget body;

  @override
  State<_UiShellPane> createState() => _UiShellPaneState();
}

class _UiShellPaneState extends State<_UiShellPane> {
  final _bodyLoading = UiBodyLoadingTracker();
  bool _scrolled = false;

  @override
  void dispose() {
    _bodyLoading.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical || notification.depth != 0) {
      return false;
    }
    final next = notification.metrics.pixels > 0.5;
    if (next != _scrolled) setState(() => _scrolled = next);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final header = widget.header;
    return UiBodyLoadingScope(
      tracker: _bodyLoading,
      child: Column(
        children: [
          if (header != null)
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: widget.maxWidth),
                child: header,
              ),
            ),
          Expanded(
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ScrollGutters(
                    maxWidth: widget.maxWidth,
                    child: SafeArea(
                      top: false,
                      bottom: widget.wide,
                      child: widget.body,
                    ),
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: ListenableBuilder(
                      listenable: _bodyLoading,
                      builder: (context, _) {
                        if (_bodyLoading.showTopProgressBar) {
                          return Semantics(
                            label: '正在更新',
                            liveRegion: true,
                            excludeSemantics: true,
                            child: const LinearProgressIndicator(
                              key: ValueKey<String>('shell-sync-progress'),
                              minHeight: 3,
                              backgroundColor: Colors.transparent,
                            ),
                          );
                        }
                        if (header != null && _scrolled) {
                          return SizedBox(
                            height: 1,
                            child: ColoredBox(
                              key: const ValueKey<String>(
                                'shell-header-scrolled-divider',
                              ),
                              color: Theme.of(context)
                                  .colorScheme
                                  .outlineVariant
                                  .withValues(alpha: 0.65),
                            ),
                          );
                        }
                        return const SizedBox.shrink();
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
