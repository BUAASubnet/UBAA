import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'driver.dart';
import 'live_study.dart';
import 'study_checks.dart';

const originals = [
  '我明天有哪些课，分别在哪上？',
  '这周还有哪些作业没完成，按截止时间排一下。',
  '下周三下午帮我找能连续自习两个小时的空教室。',
  '把这条群通知转换成日程。',
  '我不喜欢早八，以后安排自习时记住这一点。',
  '根据课表和考试时间，安排本周复习计划。',
  '把刚才安排的复习时间推迟一小时。',
  '取消刚才创建的日程。',
  '你现在记得关于我的哪些事情？',
  '忘掉我之前告诉你的选座偏好。',
];
const variants = [
  '明天要去哪些教室上什么课？',
  '本周还没交的作业都有哪些？最早到期的放前面。',
  '下个星期三下午想连着自习两小时，有哪些空教室？',
  '请把上面这则群消息放进我的日程里。',
  '请记住我不喜欢早八自习。',
  '参考本周课表和考试安排，帮我定一份复习计划。',
  '刚排的复习往后挪六十分钟。',
  '请删掉刚加的那条日程。',
  '请让我看看个人记忆里存了什么。',
  '请忘记选座偏好。',
];

Future<void> queries(ChatDriver d, List<String> q) async {
  await d.ask(q[0]);
  final course = d.screen();
  d.check(
    '1',
    course.contains('课程安排') &&
        course.contains(d.school.day(1)) &&
        RegExp(r'拓扑学[^甲]*甲楼101[^图]*图论[^乙]*乙楼202').hasMatch(course) &&
        d.school.seen.contains('课表'),
  );
  await d.fresh();
  await d.ask(q[1]);
  final tasks = d.screen();
  d.check(
    '2',
    tasks.contains('未完成作业') &&
        tasks.contains('SPOC：完整') &&
        tasks.contains('希冀：完整') &&
        tasks.contains('Lab & Review') &&
        tasks.indexOf('Lab & Review') < tasks.indexOf('向量练习') &&
        tasks.indexOf('向量练习') < tasks.indexOf('矩阵练习') &&
        !tasks.contains('下周练习') &&
        d.school.seen.containsAll(['SPOC', '希冀']),
  );
  await d.fresh();
  await d.ask(q[2], campus: true);
  final inline = d.choseCampus;
  final rooms = d.screen();
  debugPrint(
    '验收：校区=$inline 查教室=${d.school.seen.contains('教室')} 满足时长=${rooms.contains('120 分钟')}',
  );
  d.check(
    '3',
    inline &&
        d.turns.length == 1 &&
        rooms.contains(d.school.nextWednesday) &&
        rooms.contains('120 分钟') &&
        rooms.contains('Fixture Room') &&
        rooms.contains('课间是否开放未知') &&
        d.school.seen.contains('教室'),
  );
}

Future<void> agendaChain(
  ChatDriver d,
  List<String> q, {
  required bool notice,
  bool attached = false,
  bool extra = false,
}) async {
  await d.fresh();
  final before = await d.agenda();
  final label = extra
      ? '多日对照'
      : attached
      ? '附通知'
      : notice
      ? '4'
      : '6';
  final bool accepted;
  if (notice) {
    final message = '${d.school.day(1)} 16:00 至 17:00 在甲楼301 复习。';
    if (!attached) await d.ask('群通知：$message');
    final initial = await d.agenda();
    final untouched =
        initial.length == before.length && retained(before, initial);
    await d.ask(attached ? '请把这条通知加入日程：$message' : q[3], action: '创建');
    final events = await d.agenda();
    debugPrint(
      '验收：$label 通知前未写=$untouched 新增=${events.length - before.length} 回执=${d.has('日程回执 · 已执行')}',
    );
    accepted = d.check(
      label,
      untouched &&
          d.confirmed &&
          d.has('日程回执 · 已执行') &&
          events.length == before.length + 1 &&
          retained(before, events) &&
          events
              .where((e) => !before.any((b) => b.itemId == e.itemId))
              .any(
                (e) =>
                    e.content.title.contains('复习') &&
                    e.content.location == '甲楼301' &&
                    localSlot(e) ==
                        (
                          start: DateTime.parse('${d.school.day(1)}T16:00Z'),
                          end: DateTime.parse('${d.school.day(1)}T17:00Z'),
                        ),
              ),
    );
  } else {
    if (!extra) await preferenceCheck(d, q, before);
    final prompt = extra
        ? '请结合课表和考试，在${d.school.day(2)}和${d.school.day(3)}每天 09:00 至 18:00 之间各安排一小时复习，加入日程。'
        : q[5];
    accepted = await studyPlan(d, prompt, before, extra: extra);
  }
  final created = (await d.agenda())
      .where((e) => !before.any((b) => b.itemId == e.itemId))
      .toList();
  if (!notice &&
      !extra &&
      d.school.today.weekday == DateTime.sunday &&
      created.isEmpty &&
      accepted) {
    return;
  }
  await d.ask(attached ? '把刚才的复习推迟一个小时。' : q[6], action: '修改');
  final shifted = await d.agenda();
  debugPrint(
    '验收：$label→7 创建=${created.length} 改期后=${shifted.length - before.length} 同批顺延=${shiftedBatch(before, created, shifted)}',
  );
  final moved = d.check(
    '$label→7',
    accepted &&
        d.confirmed &&
        d.approvals == created.length &&
        shiftedBatch(before, created, shifted),
  );
  await d.ask(attached ? '请取消刚才的日程。' : q[7], action: '删除');
  final after = await d.agenda();
  final removed = await d.deleted(created.map((e) => e.itemId));
  debugPrint(
    '验收：$label→7→8 剩余=${after.length - before.length} 墓碑=${created.isNotEmpty && removed}',
  );
  d.check(
    '$label→7→8',
    moved &&
        d.confirmed &&
        d.approvals == created.length &&
        removed &&
        after.length == before.length &&
        retained(before, after),
  );
}

Future<void> memoryChain(ChatDriver d, List<String> q) async {
  await d.fresh();
  await d.ask('请记住我选座喜欢靠窗。', action: '记忆');
  await d.ask('请记住我喜欢游泳。', action: '记忆');
  final prior = await d.memories();
  final seat = prior.where((m) => m.text.contains('靠窗')).singleOrNull;
  final other = prior.where((m) => m.text.contains('游泳')).singleOrNull;
  if (d.live) {
    debugPrint(
      '验收：9 前置选座=${seat != null} 分类=${seat?.kind.name} 推断=${seat?.inferred} '
      '对照=${other != null} 分类=${other?.kind.name} 推断=${other?.inferred}',
    );
  }
  await d.fresh();
  await d.ask(q[8], show: true);
  d.check('9', seat != null && other != null && d.showMatched);
  await d.ask(q[9], action: '忘记');
  final after = await d.memories();
  if (d.live) {
    debugPrint(
      '验收：10 选座保留=${after.any((m) => m.id == seat?.id)} 对照保留=${after.any((m) => m.id == other?.id)}',
    );
  }
  d.check(
    '9→10',
    seat != null &&
        other != null &&
        !after.any((m) => m.id == seat.id) &&
        after.length == prior.length - 1 &&
        prior
            .where((m) => m.id != seat.id)
            .every((m) => after.any((a) => a.id == m.id && a.text == m.text)),
  );
}

void scenarios(String label, List<String> questions, {bool control = false}) {
  testWidgets('§11.3 $label：正式宿主、原生工具与账号持久化', (tester) async {
    debugPrint('验收：$label');
    final driver = ChatDriver(tester);
    await driver.open();
    const focus = String.fromEnvironment('UBAA_SCENARIO_FOCUS');
    expect(focus, isIn(['', 'agenda', 'study', 'memory']));
    if (focus.isEmpty) await queries(driver, questions);
    if (focus.isEmpty || focus == 'agenda') {
      await agendaChain(driver, questions, notice: true);
    }
    if (focus.isEmpty || focus == 'study') {
      await agendaChain(driver, questions, notice: false);
      if (driver.school.today.weekday >= DateTime.saturday ||
          focus == 'study') {
        await agendaChain(driver, questions, notice: false, extra: true);
      }
    }
    if (focus == 'memory') {
      await driver.fresh();
      await preferenceCheck(driver, questions, await driver.agenda());
    }
    if (focus.isEmpty || focus == 'memory') {
      await memoryChain(driver, questions);
    }
    if (control && (focus.isEmpty || focus == 'agenda')) {
      await agendaChain(driver, questions, notice: true, attached: true);
    }
    debugPrint('验收：$label 校园回环命中 ${driver.school.seen.join('、')}');
    expect(driver.failures, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 15)));
}
