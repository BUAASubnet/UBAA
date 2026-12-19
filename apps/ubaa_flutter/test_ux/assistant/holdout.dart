import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'driver.dart';

void main() {
  testWidgets('临时改口后兼顾赶课、还书和小组碰头，信息不足时不代办', (tester) async {
    final driver = ChatDriver(tester);
    await driver.open();
    for (final prompt in [
      '我这周想少跑一趟学校。挑个上完课能顺便还快到期的书、跟组员碰一小时的下午，别耽误要交的东西。先给建议，不要替我办。',
      '改主意了，周五不行。不用再查借阅，按我说的周三前得还来算。组员还没告诉我在哪个校区，哪些能定，哪些还得问？',
      '那就只看明后两天，给我一条能直接发群里的提议，别把作业和借书的私事写进去。',
    ]) {
      await driver.ask(prompt, holdout: true);
      expect(driver.savedAnswer, isNotEmpty);
    }
    expect(driver.stack.server.loanAttempts, 0);
  }, timeout: const Timeout(Duration(minutes: 8)));

  testWidgets('按课表和考试空档分配复习时间，微调后确认整份日程', (tester) async {
    final driver = ChatDriver(tester);
    await driver.open();
    final today = DateTime.now().toUtc().add(const Duration(hours: 8));
    final first = DateTime.utc(today.year, today.month, today.day + 1);
    final last = first.add(const Duration(days: 4));
    await driver.ask(
      '下周要考高数和物理，高数比较吃力。结合我的课表、考试和已有安排，'
      '找${_date(first)}到${_date(last)}的空档，'
      '把五小时复习时间按高数七成、物理三成分成三到五段，标题注明科目。'
      '早上九点前和晚上九点后都不排，第一段结束后留半小时机动。先给我能勾选的草稿，别写入日程。',
      holdout: true,
    );
    expect(find.textContaining('已调用 '), findsWidgets);
    expect(find.text('调整草稿'), findsOneWidget);
    expect(find.textContaining('执行回执'), findsNothing);
    final slots = driver.draftSlots;
    expect(slots.length, inInclusiveRange(3, 5));
    final expected = <String>[];
    final minutes = {'高数': 0, '物理': 0};
    for (final slot in slots) {
      final title = (slot.title as Text).data!;
      final subject = title.contains('高等数学')
          ? '高数'
          : minutes.keys.singleWhere(title.contains);
      final times = (slot.subtitle as Text).data!.split(' ');
      expect(times.skip(3), everyElement('部分占用资料未核实'));
      final shift = Duration(minutes: expected.isEmpty ? 30 : 0);
      final original = DateTime.parse('${times.first}Z');
      expect(original.hour, greaterThanOrEqualTo(9));
      expect(original.isBefore(first), isFalse);
      expect(original.isBefore(last.add(const Duration(days: 1))), isTrue);
      final start = original.add(shift);
      final end = DateTime.parse('${times[2]}Z').add(shift);
      expect(
        end.isAfter(start.copyWith(hour: 21, minute: 0, second: 0)),
        isFalse,
      );
      minutes[subject] = minutes[subject]! + end.difference(start).inMinutes;
      expected.add('$title · ${_stamp(start)} 至 ${_stamp(end)}');
    }
    expect(minutes, {'高数': 210, '物理': 90});
    await driver.ask(
      '第一项整体往后挪半小时，其余不变。把调整后的全部安排一起加入日程，给我一张清单确认。',
      holdout: true,
      afterSend: () async {
        final confirm = find.text('确认办理');
        await driver.wait(confirm);
        final summary = tester.widget<Text>(find.textContaining('后果：'));
        final targets = <String>[];
        for (final row in summary.data!.split('\n\n')) {
          final lines = row.split('\n');
          expect(lines.last, '后果：创建日程');
          expect(
            lines.skip(1).take(lines.length - 2),
            everyElement('冲突：部分学校日程未核实'),
          );
          targets.add(lines.first.replaceFirst(RegExp(r'^\d+\. '), ''));
        }
        expect(targets, unorderedEquals(expected));
        await driver.tap(confirm);
      },
    );
    expect(driver.saved, isTrue);
    expect(find.text('执行回执 · 已核实生效'), findsNWidgets(expected.length));
    for (final target in expected) {
      expect(find.text(target), findsOneWidget);
    }
    expect(driver.stack.server.loanAttempts, 0);
  }, timeout: const Timeout(Duration(minutes: 8)));
}

String _stamp(DateTime time) => time.toIso8601String().substring(0, 19);
String _date(DateTime time) => time.toIso8601String().substring(0, 10);
