import 'package:flutter/material.dart';

import '../../../shared/create_button.dart';
import '../../../theme.dart';

/// 装配主区和可选的侧栏与详情栏，范围切换和新建交给日程页处理。
class AgendaPageLayout extends StatelessWidget {
  const AgendaPageLayout({
    super.key,
    required this.scale,
    required this.toolbar,
    required this.header,
    required this.content,
    required this.onMove,
    required this.onCreate,
    this.sidebar,
    this.detail,
  });

  final double scale;
  final Widget toolbar;
  final Widget header;
  final Widget content;
  final ValueChanged<int> onMove;
  final VoidCallback? onCreate;
  final List<Widget>? sidebar;
  final Widget? detail;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      toolbar,
      Expanded(
        child: Stack(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (sidebar case final items?) ...[
                  SizedBox(
                    width: 296 * scale,
                    key: const ValueKey('agenda-sidebar'),
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(
                        UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width),
                        8,
                        16,
                        16,
                      ),
                      children: items,
                    ),
                  ),
                  const VerticalDivider(width: 1),
                ],
                Expanded(
                  // 日程内左右滑动切换日期范围，不交给外层分页切换底栏页面。
                  child: GestureDetector(
                    key: const ValueKey('agenda-swipe'),
                    behavior: HitTestBehavior.translucent,
                    onHorizontalDragEnd: (details) {
                      final v = details.primaryVelocity ?? 0;
                      if (v.abs() > 200) onMove(v < 0 ? 1 : -1);
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        header,
                        Expanded(child: content),
                      ],
                    ),
                  ),
                ),
                if (detail case final pane?) ...[
                  const VerticalDivider(width: 1),
                  SizedBox(
                    width: 320 * scale,
                    key: const ValueKey('agenda-detail-pane'),
                    child: pane,
                  ),
                ],
              ],
            ),
            ubaaPositionedCreateButton(
              key: const ValueKey('agenda-create'),
              tooltip: '新建事项',
              onPressed: onCreate,
            ),
          ],
        ),
      ),
    ],
  );
}
