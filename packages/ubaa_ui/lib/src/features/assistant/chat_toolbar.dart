import 'package:flutter/material.dart';

/// 只在半屏标题栏识别下拉，消息区仍由滚动视图处理。
class AiHalfScreenBar extends StatefulWidget implements PreferredSizeWidget {
  const AiHalfScreenBar(this.bar, {super.key});
  final AppBar bar;

  @override
  Size get preferredSize => bar.preferredSize;

  @override
  State<AiHalfScreenBar> createState() => _AiHalfScreenBarState();
}

class _AiHalfScreenBarState extends State<AiHalfScreenBar> {
  late double _startY;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onVerticalDragStart: (details) => _startY = details.globalPosition.dy,
    onVerticalDragEnd: (details) {
      if (details.globalPosition.dy - _startY >= kMinInteractiveDimension &&
          ModalRoute.isCurrentOf(context) == true) {
        Navigator.maybePop(context);
      }
    },
    child: widget.bar,
  );
}

class AiChatToolbar extends StatelessWidget {
  const AiChatToolbar({
    required this.title,
    required this.temporary,
    required this.busy,
    required this.onToggleTemporary,
    super.key,
  });

  final String title;
  final bool temporary;
  final bool busy;
  final VoidCallback? onToggleTemporary;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Row(
      children: [
        Expanded(
          child: Text(
            temporary ? '不保存到历史记录' : title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        if (onToggleTemporary != null)
          TextButton.icon(
            onPressed: busy ? null : onToggleTemporary,
            icon: Icon(
              temporary
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 18,
            ),
            label: Text(temporary ? '退出临时对话' : '临时对话'),
          ),
      ],
    ),
  );
}
