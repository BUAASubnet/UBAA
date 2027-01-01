import 'package:flutter/material.dart';
import '../../shared/create_button.dart';

/// 「+」按钮：点开后在上方展开「上传文件」「新建文件夹」，点空白处收起。
class BhpanCreateMenu extends StatefulWidget {
  const BhpanCreateMenu({
    super.key,
    required this.enabled,
    this.onUpload,
    this.onUploadWithPolicy,
    this.onNewFolder,
  });
  final bool enabled;
  final VoidCallback? onUpload, onUploadWithPolicy, onNewFolder;
  @override
  State<BhpanCreateMenu> createState() => BhpanCreateMenuState();
}

class BhpanCreateMenuState extends State<BhpanCreateMenu>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _curve;
  late final Animation<Offset> _slide;
  final _overlay = OverlayPortalController();
  final _anchor = LayerLink();
  bool get _open => _controller.status != AnimationStatus.dismissed;

  /// 若菜单正展开则收起并返回 true，供页面级 Esc 等快捷键优先处理。
  bool closeIfOpen() {
    if (!_open) return false;
    _controller.reverse();
    return true;
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addStatusListener(_onStatus);
    _curve = CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
    _slide = Tween(
      begin: const Offset(0, .3),
      end: Offset.zero,
    ).animate(_curve);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && _overlay.isShowing) {
      _overlay.hide();
    }
  }

  @override
  void didUpdateWidget(covariant BhpanCreateMenu old) {
    super.didUpdateWidget(old);
    if (!widget.enabled && _open) _controller.reverse();
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatus);
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _toggle() {
    if (_open) {
      _controller.reverse();
    } else {
      _overlay.show();
      _controller.forward();
    }
  }

  void _pick(VoidCallback? action) {
    _controller.reverse();
    action?.call();
  }

  Widget _buildOption(
    ColorScheme colors,
    String label,
    IconData icon,
    VoidCallback? action,
    Key key,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: FloatingActionButton.extended(
      key: key,
      heroTag: null,
      elevation: 2,
      backgroundColor: colors.surfaceContainerHigh,
      foregroundColor: colors.onSurface,
      onPressed: action == null ? null : () => _pick(action),
      icon: Icon(icon),
      label: Text(label),
    ),
  );

  Widget _buildButton() => ubaaCreateButton(
    key: const ValueKey('bhpan-create'),
    tooltip: _open ? '收起' : '上传或新建',
    onPressed: widget.enabled ? _toggle : null,
    open: _curve,
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Stack(
      children: [
        Positioned(
          right: ubaaCreateButtonMargin,
          bottom: ubaaCreateButtonMargin,
          child: OverlayPortal(
            controller: _overlay,
            overlayChildBuilder: (context) => AnimatedBuilder(
              animation: _controller,
              builder: (context, _) => Stack(
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _controller.reverse,
                      child: ColoredBox(
                        color: colors.scrim.withValues(
                          alpha: .18 * _curve.value,
                        ),
                      ),
                    ),
                  ),
                  CompositedTransformFollower(
                    link: _anchor,
                    targetAnchor: Alignment.bottomRight,
                    followerAnchor: Alignment.bottomRight,
                    showWhenUnlinked: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        FadeTransition(
                          opacity: _curve,
                          child: SlideTransition(
                            position: _slide,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                if (widget.onNewFolder != null)
                                  _buildOption(
                                    colors,
                                    '新建文件夹',
                                    Icons.create_new_folder_outlined,
                                    widget.onNewFolder,
                                    const ValueKey('bhpan-create-folder'),
                                  ),
                                if (widget.onUploadWithPolicy != null)
                                  _buildOption(
                                    colors,
                                    '上传（重命名/覆盖）',
                                    Icons.published_with_changes_outlined,
                                    widget.onUploadWithPolicy,
                                    const ValueKey(
                                      'bhpan-create-upload-policy',
                                    ),
                                  ),
                                if (widget.onUpload != null)
                                  _buildOption(
                                    colors,
                                    '上传文件',
                                    Icons.upload_file,
                                    widget.onUpload,
                                    const ValueKey('bhpan-create-upload'),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        _buildButton(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            child: CompositedTransformTarget(
              link: _anchor,
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) => _open
                    ? const SizedBox.square(dimension: 56)
                    : _buildButton(),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
