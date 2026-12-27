import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/src/ui/app/profile.dart';
import 'package:ubaa_app/src/ui/features/agenda/calendar_values.dart';
import 'package:ubaa_app/src/ui/features/agenda/format.dart';
import 'package:ubaa_app/src/ui/features/coursework/assignment_content.dart';
import 'package:ubaa_app/src/ui/features/home/todo_card.dart';
import 'package:ubaa_app/src/ui/shared/when.dart';
import 'package:ubaa_app/src/ui/theme.dart';

void main() {
  test(
    'uiShortDeadline 与 uiDeadlineHint 按偏好将 00:00 显示为前一天 23:59 且不改真实逾期判定',
    () {
      final now = DateTime(2026, 4, 10, 14, 0);
      final raw = '2026-04-11 00:00:00';
      final parsed = uiParseCampusTime(raw)!;

      expect(
        uiShortDeadline(raw, now: now, adjustMidnight: false),
        '4月11日 00:00',
      );
      expect(
        uiShortDeadline(raw, now: now, adjustMidnight: true),
        '4月10日 23:59',
      );
      expect(uiDeadlineHint(parsed, now: now, adjustMidnight: false), '明天截止');
      expect(uiDeadlineHint(parsed, now: now, adjustMidnight: true), '今天截止');
      // 真实截止时刻未到（23:59:30）不误判已截止，到达 00:00 后才已截止。
      expect(
        uiDeadlineHint(
          parsed,
          now: DateTime(2026, 4, 10, 23, 59, 30),
          adjustMidnight: true,
        ),
        '今天截止',
      );
      expect(
        uiDeadlineHint(
          parsed,
          now: DateTime(2026, 4, 11, 0, 0),
          adjustMidnight: true,
        ),
        '已截止',
      );
      // 纯日期不含时刻时不误调到前一天；非 00:00 时刻不变。
      expect(
        uiShortDeadline('2026-04-11', now: now, adjustMidnight: true),
        '4月11日',
      );
      expect(
        uiShortDeadline('2026-04-11 00:01:00', now: now, adjustMidnight: true),
        '4月11日 00:01',
      );
    },
  );

  test('日程截止日期与时间文案按偏好将次日 00:00 归入前一天 23:59', () {
    final timing = AgendaTiming(
      kind: AgendaTimingKind.deadline,
      due: AgendaTime(
        rfc3339: '2026-04-11T00:00:00+08:00',
        timezone: 'Asia/Shanghai',
      ),
    );
    final entry = AgendaEntry(
      timing: timing,
      completed: false,
      hidden: false,
      soon: false,
      school: SchoolAgendaItem(
        key: SchoolAgendaKey(source: 'spoc', upstreamId: 'hw-1'),
        timing: timing,
        title: '高数作业',
        subtitle: '数学分析',
        statusLabel: '未提交',
        upstreamStatus: AgendaUpstreamStatus(
          feature: AgendaFeature.spoc,
          completed: false,
        ),
        navigation: AgendaNavigation(feature: AgendaFeature.spoc),
        homeTodo: true,
      ),
    );

    expect(agendaWhen(entry, adjustMidnight: false), '00:00 截止');
    expect(agendaWhen(entry, adjustMidnight: true), '23:59 截止');
    expect(
      agendaDay(agendaEntryDate(entry, adjustMidnight: false)!),
      DateTime.utc(2026, 4, 11),
    );
    expect(
      agendaDay(agendaEntryDate(entry, adjustMidnight: true)!),
      DateTime.utc(2026, 4, 10),
    );

    final byDay = agendaEntriesByDay(
      [entry],
      DateTime.utc(2026, 4, 10),
      2,
      adjustMidnight: true,
    );
    expect(byDay[DateTime.utc(2026, 4, 10)], [entry]);
    expect(byDay[DateTime.utc(2026, 4, 11)], isNull);
  });

  test('ThemePreferenceStore 持久化读写 00:00 截止显示偏好', () async {
    final values = MemoryPreferenceValues();
    final store = ThemePreferenceStore(values: values);
    expect(await store.readAdjustMidnightDeadline(), isFalse);
    await store.writeAdjustMidnightDeadline(true);
    expect(await store.readAdjustMidnightDeadline(), isTrue);
    await store.writeAdjustMidnightDeadline(false);
    expect(await store.readAdjustMidnightDeadline(), isFalse);
  });

  testWidgets('作业卡片与首页待办随 UiDisplayPreferencesScope 立即更新 00:00 显示', (
    tester,
  ) async {
    final fixedNow = DateTime.utc(2026, 4, 10, 6, 0); // 北京时间 2026-04-10 14:00
    final assignment = const SpocAssignmentSummary(
      assignmentId: 'a1',
      courseId: 'c1',
      courseName: '软件工程',
      title: '实验报告',
      dueTime: '2026-04-11 00:00:00',
      submissionStatus: SpocSubmissionStatus.unsubmitted,
      submissionStatusText: '未提交',
    );
    final todo = HomeTodo(
      id: 'spoc:a1',
      feature: FeatureId.spoc,
      title: '实验报告',
      subtitle: '软件工程',
      statusLabel: '未提交',
      timeLabel: '明天 00:00 截止',
      sortTime: DateTime.utc(2026, 4, 11, 0, 0),
      deadline: DateTime.utc(2026, 4, 11, 0, 0),
      soon: true,
    );

    Future<void> pumpWith({required bool adjust}) => withClock(
      Clock.fixed(fixedNow),
      () => tester.pumpWidget(
        MaterialApp(
          home: UiDisplayPreferencesScope(
            adjustMidnightDeadline: adjust,
            child: Scaffold(
              body: Column(
                children: [
                  AssignmentCard.spoc(assignment),
                  SizedBox(
                    height: 120,
                    child: HomeTodoCard(
                      item: todo,
                      now: DateTime.utc(2026, 4, 10, 14, 0),
                      onTap: () {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    await pumpWith(adjust: false);
    expect(find.textContaining('4月11日 00:00'), findsOneWidget);
    expect(find.textContaining('明天 00:00 截止'), findsOneWidget);

    await pumpWith(adjust: true);
    expect(find.textContaining('4月10日 23:59'), findsOneWidget);
    expect(find.textContaining('今天截止'), findsOneWidget);
    expect(find.textContaining('今天 23:59 截止'), findsOneWidget);
  });

  testWidgets('设置页个性化卡片展示并回调 00:00 截止开关', (tester) async {
    bool? toggled;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProfileView(
            user: null,
            settingsOnly: true,
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
            appearance: UiAppearanceSettings(
              adjustMidnightDeadline: false,
              onAdjustMidnightDeadlineChanged: (value) => toggled = value,
            ),
          ),
        ),
      ),
    );

    final tile = find.byKey(const ValueKey('adjust-midnight-deadline'));
    expect(tile, findsOneWidget);
    await tester.tap(tile);
    await tester.pump();
    expect(toggled, isTrue);
  });
}
