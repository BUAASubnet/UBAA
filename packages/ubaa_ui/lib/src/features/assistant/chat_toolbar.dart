import 'package:flutter/material.dart';

/// 只在半屏标题栏识别下拉，消息区仍由滚动视图处理。
class AiHalfScreenBar extends StatefulWidget implements PreferredSizeWidget {
  const AiHalfScreenBar(this.bar, {super.key});
  final AppBar bar;

  @override
  Size get preferredSize => Size.fromHeight(bar.preferredSize.height + 12);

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
    child: Column(
      children: [
        Container(
          width: 36,
          height: 4,
          margin: const EdgeInsets.symmetric(vertical: 4),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.outlineVariant,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        Expanded(child: widget.bar),
      ],
    ),
  );
}

class AiChatTitle extends StatelessWidget {
  const AiChatTitle(this.title, {required this.temporary, super.key});
  final String title;
  final bool temporary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = Text(title, maxLines: 1, overflow: TextOverflow.ellipsis);
    if (!temporary) return name;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Flexible(child: name),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: theme.colorScheme.secondaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.visibility_off_outlined,
                  size: 14,
                  color: theme.colorScheme.onSecondaryContainer,
                ),
                const SizedBox(width: 4),
                Text(
                  '临时对话 · 不保存历史',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
