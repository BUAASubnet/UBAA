import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// 可缩放预览控制器：支持按钮缩放、双击切换与一键复位。
class UiZoomController extends TransformationController {
  Size _viewport = Size.zero;

  void reset() => value = Matrix4.identity();

  void zoomBy(double factor, {double minScale = 1, double maxScale = 5}) {
    final scale = (value.getMaxScaleOnAxis() * factor).clamp(
      minScale,
      maxScale,
    );
    if (scale <= 1) {
      reset();
      return;
    }
    value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setEntry(0, 3, _viewport.width * (1 - scale) / 2)
      ..setEntry(1, 3, _viewport.height * (1 - scale) / 2);
  }

  void toggleDoubleTap(
    Offset focalPoint, {
    double targetScale = 2.5,
    double maxScale = 5,
  }) {
    if (value.getMaxScaleOnAxis() > 1.05) {
      reset();
      return;
    }
    final scale = targetScale.clamp(1.0, maxScale);
    if (scale <= 1) {
      reset();
      return;
    }
    final tx = (_viewport.width / 2 - focalPoint.dx * scale).clamp(
      _viewport.width * (1 - scale),
      0.0,
    );
    final ty = (_viewport.height / 2 - focalPoint.dy * scale).clamp(
      _viewport.height * (1 - scale),
      0.0,
    );
    value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setEntry(0, 3, tx)
      ..setEntry(1, 3, ty);
  }
}

/// 统一的图片/示意图缩放画布：内置手势缩放、触控板缩放、双击缩放/复位与内存图片释放。
class UiZoomableImage extends StatefulWidget {
  const UiZoomableImage({
    super.key,
    this.image,
    this.child,
    this.controller,
    this.minScale = 1,
    this.maxScale = 5,
    this.fillViewport = false,
    this.backgroundColor,
    this.borderRadius,
    this.padding,
    this.semanticLabel,
    this.errorText,
    this.errorStyle,
    this.evictOnDispose = false,
  }) : assert(image != null || child != null);

  UiZoomableImage.memory({
    super.key,
    required Uint8List bytes,
    this.controller,
    this.minScale = 1,
    this.maxScale = 5,
    this.fillViewport = false,
    this.backgroundColor,
    this.borderRadius,
    this.padding,
    this.semanticLabel,
    this.errorText,
    this.errorStyle,
    this.evictOnDispose = true,
  }) : image = MemoryImage(bytes),
       child = null;

  final ImageProvider? image;
  final Widget? child;
  final UiZoomController? controller;
  final double minScale;
  final double maxScale;
  final bool fillViewport;
  final Color? backgroundColor;
  final BorderRadius? borderRadius;
  final EdgeInsetsGeometry? padding;
  final String? semanticLabel;
  final String? errorText;
  final TextStyle? errorStyle;
  final bool evictOnDispose;

  @override
  State<UiZoomableImage> createState() => _UiZoomableImageState();
}

class _UiZoomableImageState extends State<UiZoomableImage> {
  UiZoomController? _ownedController;
  Offset _doubleTapPosition = Offset.zero;

  UiZoomController get _controller =>
      widget.controller ?? (_ownedController ??= UiZoomController());

  @override
  void didUpdateWidget(covariant UiZoomableImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == null && widget.controller != null) {
      _ownedController?.dispose();
      _ownedController = null;
    }
    if (oldWidget.evictOnDispose &&
        oldWidget.image != null &&
        oldWidget.image != widget.image) {
      _evict(oldWidget.image);
    }
  }

  @override
  void dispose() {
    if (widget.evictOnDispose) _evict(widget.image);
    _ownedController?.dispose();
    super.dispose();
  }

  void _evict(ImageProvider? provider) {
    if (provider is MemoryImage) {
      unawaited(provider.evict(cache: PaintingBinding.instance.imageCache));
    }
  }

  Widget _buildContent() {
    if (widget.child case final child?) return child;
    return Image(
      image: widget.image!,
      fit: BoxFit.contain,
      semanticLabel: widget.semanticLabel,
      errorBuilder: widget.errorText == null
          ? null
          : (_, _, _) => Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(widget.errorText!, style: widget.errorStyle),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget content = _buildContent();
    if (widget.borderRadius case final radius?) {
      content = ClipRRect(borderRadius: radius, child: content);
    }
    Widget viewer = LayoutBuilder(
      builder: (context, constraints) {
        final controller = _controller;
        if (constraints.hasBoundedWidth && constraints.hasBoundedHeight) {
          controller._viewport = constraints.biggest;
        }
        final child =
            widget.fillViewport &&
                constraints.hasBoundedWidth &&
                constraints.hasBoundedHeight
            ? SizedBox(
                width: constraints.maxWidth,
                height: constraints.maxHeight,
                child: content,
              )
            : content;
        return Builder(
          builder: (gestureContext) {
            void syncViewport() {
              if (!gestureContext.mounted) return;
              final box = gestureContext.findRenderObject();
              if (box is RenderBox && box.hasSize && box.size.isFinite) {
                controller._viewport = box.size;
              }
            }

            WidgetsBinding.instance.addPostFrameCallback((_) => syncViewport());
            return GestureDetector(
              onDoubleTapDown: (details) {
                syncViewport();
                _doubleTapPosition = details.localPosition;
              },
              onDoubleTap: () {
                syncViewport();
                controller.toggleDoubleTap(
                  _doubleTapPosition,
                  maxScale: widget.maxScale,
                );
              },
              child: InteractiveViewer(
                transformationController: controller,
                minScale: widget.minScale,
                maxScale: widget.maxScale,
                trackpadScrollCausesScale: true,
                onInteractionEnd: (_) {
                  if (controller.value.getMaxScaleOnAxis() <= 1.001) {
                    controller.reset();
                  }
                },
                child: child,
              ),
            );
          },
        );
      },
    );
    if (widget.backgroundColor case final color?) {
      viewer = ColoredBox(color: color, child: viewer);
    }
    if (widget.padding case final padding?) {
      viewer = Padding(padding: padding, child: viewer);
    }
    return viewer;
  }
}

/// 全屏深色图片缩放预览弹窗：支持关闭、双击/捏合缩放与可选保存按钮。
Future<void> showUiImageViewer(
  BuildContext context, {
  ImageProvider? image,
  Widget? child,
  String? semanticLabel,
  String? errorText,
  String closeTooltip = '关闭',
  double minScale = 1,
  double maxScale = 5,
  Color? backgroundColor,
  Future<void> Function(BuildContext dialogContext)? onSave,
  Key? saveButtonKey,
}) {
  assert(image != null || child != null);
  return showDialog<void>(
    context: context,
    builder: (_) => _UiFullscreenImageDialog(
      image: image,
      semanticLabel: semanticLabel,
      errorText: errorText,
      closeTooltip: closeTooltip,
      minScale: minScale,
      maxScale: maxScale,
      backgroundColor: backgroundColor ?? Colors.black.withValues(alpha: .92),
      onSave: onSave,
      saveButtonKey: saveButtonKey,
      child: child,
    ),
  );
}

class _UiFullscreenImageDialog extends StatefulWidget {
  const _UiFullscreenImageDialog({
    this.image,
    this.child,
    this.semanticLabel,
    this.errorText,
    required this.closeTooltip,
    required this.minScale,
    required this.maxScale,
    required this.backgroundColor,
    this.onSave,
    this.saveButtonKey,
  });

  final ImageProvider? image;
  final Widget? child;
  final String? semanticLabel;
  final String? errorText;
  final String closeTooltip;
  final double minScale;
  final double maxScale;
  final Color backgroundColor;
  final Future<void> Function(BuildContext dialogContext)? onSave;
  final Key? saveButtonKey;

  @override
  State<_UiFullscreenImageDialog> createState() =>
      _UiFullscreenImageDialogState();
}

class _UiFullscreenImageDialogState extends State<_UiFullscreenImageDialog> {
  bool _saving = false;

  Future<void> _handleSave() async {
    final save = widget.onSave;
    if (save == null || _saving) return;
    setState(() => _saving = true);
    try {
      await save(context);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Dialog.fullscreen(
      backgroundColor: widget.backgroundColor,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  IconButton(
                    tooltip: widget.closeTooltip,
                    color: Colors.white,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                  const Spacer(),
                  if (widget.onSave != null)
                    FilledButton.tonalIcon(
                      key: widget.saveButtonKey,
                      onPressed: _saving
                          ? null
                          : () => unawaited(_handleSave()),
                      style: FilledButton.styleFrom(
                        backgroundColor: scheme.surfaceContainerHigh,
                        foregroundColor: scheme.onSurface,
                      ),
                      icon: _saving
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.download_outlined, size: 18),
                      label: Text(_saving ? '保存中…' : '保存图片'),
                    ),
                ],
              ),
            ),
            Expanded(
              child: UiZoomableImage(
                image: widget.image,
                semanticLabel: widget.semanticLabel,
                errorText: widget.errorText,
                errorStyle: const TextStyle(color: Colors.white),
                minScale: widget.minScale,
                maxScale: widget.maxScale,
                fillViewport: true,
                child: widget.child,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
