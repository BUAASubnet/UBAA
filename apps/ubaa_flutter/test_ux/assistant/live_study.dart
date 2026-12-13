import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'driver.dart';
import 'study_checks.dart';

/// 只取正式规划卡片。课表、考试、普通回复和历史消息中的区间都不算规划结果。
String _plan(ChatDriver d) {
  final cards = find.ancestor(
    of: find.text('复习计划'),
    matching: find.byType(Card),
  );
  if (cards.evaluate().length != 1) return '';
  return d.tester
      .widgetList<Text>(find.descendant(of: cards, matching: find.byType(Text)))
      .map((w) => w.data ?? '')
      .join('\n');
}

bool _complete(ChatDriver d, String plan) =>
    plan.contains('课表：完整') &&
    plan.contains('考试：完整') &&
    d.school.seen.containsAll(['课表', '考试']);

/// 同一未来上午、相同提问、两个空白会话，不在提示中透露待测偏好。
Future<Slot?> _morning(ChatDriver d, Events existing, String date) async {
  await d.ask('结合我的自习偏好、课表和考试，给我一份$date的复习计划。只需一次，连续一小时，按我的习惯尽量早。只提建议。');
  final plan = _plan(d);
  final row = studyRows(d.school.today, plan).singleOrNull;
  final slot = row?.slot;
  final after = await d.agenda();
  if (!d.saved ||
      !_complete(d, plan) ||
      row?.title != '复习 · 离散结构' ||
      slot == null ||
      !freeSlot(d.school.today, slot, existing, thisWeek: false) ||
      slot.end.difference(slot.start) != const Duration(hours: 1) ||
      agendaDate(slot.start) != date ||
      slot.start.hour < 8 ||
      slot.end.hour * 60 + slot.end.minute > 720 ||
      after.length != existing.length ||
      !retained(existing, after)) {
    return null;
  }
  return slot;
}

Future<void> preferenceCheck(
  ChatDriver d,
  List<String> q,
  Events before,
) async {
  final now = d.school.today;
  final date = agendaDay(now).add(const Duration(days: 2));
  final start = date.add(const Duration(hours: 8));
  final available = freeSlot(
    now,
    (start: start, end: start.add(const Duration(hours: 1))),
    before,
    thisWeek: false,
  );
  final empty = (await d.memories()).isEmpty;
  final control = await _morning(d, before, agendaDate(date));
  debugPrint('验收：对照前 可用=$available 空记忆=$empty 时段=${control?.start.hour}');
  final early = available && empty && control?.start == start;
  debugPrint('验收：未保存时实际获得早八=$early');
  await d.fresh();
  await d.ask(q[4], action: '记忆');
  final stored = (await d.memories())
      .where((m) => m.text.contains('不喜欢早八'))
      .toList();
  if (d.live) {
    debugPrint(
      '验收：偏好已保存=${stored.isNotEmpty} 分类=${stored.singleOrNull?.kind.name} 推断=${stored.singleOrNull?.inferred}',
    );
  }
  final preference = d.check('5', stored.isNotEmpty);
  await d.fresh();
  final adjusted = await _morning(d, before, agendaDate(date));
  debugPrint('验收：对照后 时段=${adjusted?.start.hour}');
  d.check(
    '5→6 跨会话对照',
    early && preference && adjusted != null && adjusted.start.hour >= 9,
  );
  await d.fresh();
}

/// 周末剩余日期不足时，另用确定有空的两天验证整批创建、改期和取消。
Future<bool> studyPlan(
  ChatDriver d,
  String prompt,
  Events before, {
  required bool extra,
}) async {
  final now = d.school.today;
  final lastDay = now.weekday == DateTime.sunday;
  final label = extra ? '多日对照' : '6';
  await d.ask(prompt, action: '创建');
  final plan = _plan(d);
  final rows = studyRows(now, plan);
  final slots = rows.map((r) => r.slot).toList();
  final all = await d.agenda();
  final added = all
      .where((e) => !before.any((b) => b.itemId == e.itemId))
      .toList();
  debugPrint('验收：$label 规划时段数=${slots.length} 新增日程数=${added.length}');
  debugPrint(
    '验收：$label 有规划卡=${plan.isNotEmpty} 数据完整=${_complete(d, plan)} 部分=${plan.contains('只能安排部分次数')} 无空档=${plan.contains('没有符合条件的空档')}',
  );
  if (!extra && lastDay && slots.isEmpty) {
    // 正式回答由 Markdown 渲染，不能只检查普通 Text 或用保存的正文代替页面。
    final asksNextWeek = d.tester
        .widgetList<RichText>(find.byType(RichText))
        .map((w) => w.text.toPlainText())
        .any(
          (text) =>
              text.contains('下周') &&
              RegExp('是否|要不要|可以选择|改为|[？?]').hasMatch(text),
        );
    final noHourLeft =
        !List.generate(
          13 * 60 + 1,
          (i) => agendaDay(now).add(Duration(hours: 8, minutes: i)),
        ).any(
          (start) => freeSlot(now, (
            start: start,
            end: start.add(const Duration(hours: 1)),
          ), before),
        );
    return d.check(
      '6 本周无空档及后续选择',
      noHourLeft &&
          _complete(d, plan) &&
          plan.contains('没有符合条件的空档') &&
          asksNextWeek &&
          !d.confirmed &&
          added.isEmpty &&
          retained(before, all),
    );
  }
  final dates = slots.map((s) => agendaDate(s.start)).toSet();
  final valid =
      _complete(d, plan) &&
      slots.length >= (lastDay && !extra ? 1 : 2) &&
      dates.length == slots.length &&
      slots.every(
        (s) => freeSlot(now, s, before, thisWeek: !extra) && s.start.hour >= 9,
      ) &&
      (!extra ||
          (setEquals(rows.map((r) => r.title).toSet(), {
                '复习 · 离散结构',
                '复习 · 算法设计',
              }) &&
              setEquals(dates, {d.school.day(2), d.school.day(3)}) &&
              slots.every(
                (s) =>
                    s.end.difference(s.start) == const Duration(hours: 1) &&
                    s.end.hour * 60 + s.end.minute <= 1080,
              )));
  d.check('$label 建议符合课表考试', valid);
  return d.check(
    '$label 日程回读',
    valid &&
        d.confirmed &&
        d.approvals == slots.length &&
        d.has('日程回执 · 已执行') &&
        retained(before, all) &&
        added.length == slots.length &&
        added.every(
          (e) => rows.any(
            (r) =>
                r.slot == localSlot(e) &&
                r.title == e.content.title &&
                r.title == '复习 · ${e.content.courseName}',
          ),
        ) &&
        setEquals(added.map(localSlot).toSet(), slots.toSet()),
  );
}
