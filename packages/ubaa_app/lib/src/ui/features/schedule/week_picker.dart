import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/error_card.dart' show FriendlyErrorCard;
import '../../common/state_panel.dart' show UiStatePanel;
import '../../common/tag.dart';
import '../../shared/dialogs/sheet.dart';
import '../../shared/loading.dart';

/// 保留原教学周顺序，重复编号全部待确认，不静默挑一个当权威值。
List<Week> uiUniqueWeekOptions(ReadResult<List<Week>> result, String term) {
  final candidates = result.data
      .where((w) => w.term == term && w.serialNumber > 0)
      .toList();
  final counts = <int, int>{};
  for (final week in candidates) {
    counts[week.serialNumber] = (counts[week.serialNumber] ?? 0) + 1;
  }
  return candidates.where((w) => counts[w.serialNumber] == 1).toList();
}

final _weekDatePattern = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})');

/// 教学周起止日期：上游给「2026-09-07 00:00:00」，显示为「9月7日」；无法解析时原样显示。
String uiWeekDate(String raw) {
  final match = _weekDatePattern.firstMatch(raw.trim());
  if (match == null) return raw;
  return '${int.parse(match[2]!)}月${int.parse(match[3]!)}日';
}

class AcademicWeekDialog extends StatefulWidget {
  const AcademicWeekDialog({
    super.key,
    required this.term,
    required this.selected,
    required this.loader,
  });
  final String term;
  final int? selected;
  final Future<ReadResult<List<Week>>> Function(bool) loader;
  @override
  State<AcademicWeekDialog> createState() => _AcademicWeekDialogState();
}

class _AcademicWeekDialogState extends State<AcademicWeekDialog> {
  late Future<ReadResult<List<Week>>> _future;
  final _targetKey = GlobalKey();
  bool _scrolled = false;

  @override
  void initState() {
    super.initState();
    _future = Future.sync(() => widget.loader(false));
  }

  void _reload() {
    final next = Future<ReadResult<List<Week>>>.sync(() => widget.loader(true));
    setState(() {
      _future = next;
    });
  }

  /// 由 showUiSheet 打开的底部选择面板。
  @override
  Widget build(BuildContext context) => UiSheetBody(
    title: '选择教学周',
    // 重新获取是低频操作，放在标题右侧；底部面板下滑或点遮罩即可关闭，不再放「取消」。
    headerActions: [
      IconButton(
        tooltip: '重新获取',
        onPressed: _reload,
        icon: const Icon(Icons.refresh),
      ),
    ],
    children: [
      FutureBuilder<ReadResult<List<Week>>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const SizedBox(
              height: 64,
              child: Center(child: LoadingGlyph(dimension: 32)),
            );
          }
          if (snapshot.error case final UiError error) {
            return FriendlyErrorCard(error: error, onRetry: _reload);
          }
          if (snapshot.data?.partialError case final error?) {
            return FriendlyErrorCard(error: error, onRetry: _reload);
          }
          if (snapshot.hasError || snapshot.data == null) {
            return UiStatePanel(
              compact: true,
              icon: Icons.error_outline,
              title: '暂时无法获取教学周',
              detail: '请稍后重试',
              action: '重试',
              onAction: _reload,
            );
          }
          final options = uiUniqueWeekOptions(snapshot.data!, widget.term);
          if (options.isEmpty) {
            return const UiStatePanel(
              compact: true,
              icon: Icons.calendar_view_week_outlined,
              title: '当前暂无可选教学周',
            );
          }
          // 打开时滚到已选周（没有则本周），不用从第 1 周往下找。
          final target = options.any((w) => w.serialNumber == widget.selected)
              ? widget.selected
              : options.where((w) => w.curWeek).firstOrNull?.serialNumber;
          if (!_scrolled) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final context = _targetKey.currentContext;
              if (context != null && !_scrolled) {
                _scrolled = true;
                Scrollable.ensureVisible(context, alignment: .4);
              }
            });
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final week in options)
                ListTile(
                  key: week.serialNumber == target ? _targetKey : null,
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  // 大字或长周名时标签换到下一行，不挤压周名。
                  title: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(week.name),
                      if (week.curWeek)
                        const UiTag('本周', tone: UiTagTone.primary),
                    ],
                  ),
                  subtitle: Text(
                    '${uiWeekDate(week.startDate)} – ${uiWeekDate(week.endDate)}',
                  ),
                  selected: week.serialNumber == widget.selected,
                  trailing: week.serialNumber == widget.selected
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => Navigator.of(context).pop(week.serialNumber),
                ),
            ],
          );
        },
      ),
    ],
  );
}
