import 'dart:async';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/ui/features/home/ygdk_schedule.dart';
import 'package:ubaa_app/src/ui/features/home/shell_helpers.dart';
import '../support/home_shell_harness.dart';

void main() {
  test('本学期体育课来自整学期本地课表，查询前为未决态，隐藏课程也参与判断', () async {
    final backend = _Agenda();
    final service = AgendaService(backend);
    await service.openAccount('synthetic');
    final check = YgdkScheduleCheck();
    expect(check.hasPe, isNull);
    var epoch = 0;
    Future<void> update() => check.update(
      owner: 'synthetic',
      epoch: epoch++,
      service: service,
      term: 'current',
      now: DateTime.utc(2026, 11),
      changed: () {},
    );
    for (final (courses, expected)
        in <(List<(String, String, AgendaFeature)>, bool)>[
          ([('体育（3）', 'current', AgendaFeature.schedule)], true),
          ([('高等数学', 'current', AgendaFeature.schedule)], false),
          ([('体育', 'past', AgendaFeature.schedule)], false),
          ([('体育讲座', 'current', AgendaFeature.bykc)], false),
          ([], false),
        ]) {
      backend.read = (query) async {
        expect(query.term, 'current');
        expect(query.includeHidden, true);
        expect(DateTime.parse(query.from).isBefore(DateTime.utc(2026)), true);
        return _courses(courses);
      };
      await update();
      expect(check.hasPe, expected);
    }
    backend.read = (_) async =>
        throw const AgendaException(AgendaFailure.unavailable);
    await update();
    expect(check.hasPe, false);
  });

  test('切换账号撤销迟到课表结果，未打开日程服务时保持未决态 null', () async {
    final backend = _Agenda();
    final service = AgendaService(backend);
    await service.openAccount('a');
    final pending = Completer<AgendaQueryResult>();
    backend.read = (_) => pending.future;
    final check = YgdkScheduleCheck();
    Future<void> update(String owner, AgendaService? source) => check.update(
      owner: owner,
      epoch: 0,
      service: source,
      term: 'current',
      now: DateTime.utc(2026, 11),
      changed: () {},
    );
    final first = update('a', service);
    await Future<void>.delayed(Duration.zero);
    expect(check.hasPe, isNull);
    await update('b', null);
    pending.complete(_courses([('体育', 'current', AgendaFeature.schedule)]));
    await first;
    expect(check.hasPe, isNull);
  });

  test('体育课决定默认提醒，未决态不误关默认提醒，手动选择始终优先', () {
    for (final hasPe in [true, false]) {
      for (final manual in [null, true, false]) {
        final settings = YgdkReminderSettings(manualEnabled: manual);
        final result = effectiveYgdkReminder(settings, hasPe);
        expect(result?.enabled, manual ?? hasPe);
      }
    }
    expect(effectiveYgdkReminder(const YgdkReminderSettings(), null), isNull);
    expect(
      effectiveYgdkReminder(
        const YgdkReminderSettings(enabled: false),
        null,
      )?.enabled,
      isFalse,
    );
    expect(
      effectiveYgdkReminder(
        const YgdkReminderSettings(manualEnabled: true),
        null,
      )?.enabled,
      isTrue,
    );
    expect(
      effectiveYgdkReminder(
        const YgdkReminderSettings(manualEnabled: false),
        null,
      )?.enabled,
      isFalse,
    );
  });

  testWidgets('体育课查询完成前不提前关闭提醒，有体育课用户缓存阳光打卡待办不闪失', (tester) async {
    final backend = _Agenda();
    final service = AgendaService(backend);
    addTearDown(() async {
      final closing = service.dispose();
      await tester.pump();
      await closing;
    });
    await service.openAccount('synthetic');
    final peQuery = Completer<AgendaQueryResult>();
    backend.read = (_) => peQuery.future;

    final published = <YgdkReminderSettings?>[];
    final now = DateTime.utc(2026, 11, 10, 2);
    final ygdkTodo = HomeTodo(
      id: 'ygdk:week',
      feature: FeatureId.ygdk,
      title: '阳光打卡本周提醒',
      subtitle: '本周还差 2 次',
      statusLabel: '待打卡',
      timeLabel: '本周',
      sortTime: now,
      navigation: const OpenFeatureRootTarget(feature: FeatureId.ygdk),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: HomeShellHarness(
          fixture: ShellFixture(
            user: const UserSummary(username: 'synthetic'),
            homeClock: Clock.fixed(now),
            agenda: AgendaAccess(service: service, term: '2026-2027-1'),
            onLoadYgdkReminder: () async => const YgdkReminderSettings(),
            onPublishYgdkReminder: published.add,
            homeState: HomeState(
              now: now,
              projected: true,
              hasCachedTodos: true,
              todos: [ygdkTodo],
              schedule: const HomeScheduleState(
                date: '2026-11-10',
                slot: SlotState<ReadResult<BridgeTodaySchedule>>(
                  data: ReadResult<BridgeTodaySchedule>(
                    data: BridgeTodaySchedule(classes: [], date: '2026-11-10'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    // 提醒设置已读完、但体育课尚未查完：缓存阳光打卡待办必须继续显示，不得发布 enabled=false。
    expect(find.text('阳光打卡本周提醒'), findsOneWidget);
    expect(published, isEmpty);

    // 查到有体育课：发布 enabled=true，待办全程稳定无跳动。
    peQuery.complete(
      _courses([('体育（3）', '2026-2027-1', AgendaFeature.schedule)]),
    );
    await tester.pumpAndSettle();
    expect(find.text('阳光打卡本周提醒'), findsOneWidget);
    expect(published.map((s) => s?.enabled), [true]);
  });
}

final class _Agenda implements AgendaBackend {
  Future<AgendaQueryResult> Function(AgendaQuery)? read;
  @override
  Future<void> deactivate() async {}
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<AgendaQueryResult> query(AgendaQuery query) => read!(query);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

AgendaQueryResult _courses(List<(String, String, AgendaFeature)> courses) =>
    AgendaQueryResult(
      entries: [
        for (final (title, term, feature) in courses)
          AgendaEntry(
            timing: AgendaTiming(kind: AgendaTimingKind.undated),
            soon: false,
            completed: false,
            hidden: true,
            school: SchoolAgendaItem(
              key: SchoolAgendaKey(source: 'schedule', upstreamId: title),
              timing: AgendaTiming(kind: AgendaTimingKind.undated),
              title: title,
              subtitle: '',
              statusLabel: '',
              homeTodo: false,
              upstreamStatus: AgendaUpstreamStatus(
                feature: feature,
                completed: false,
              ),
              navigation: AgendaNavigation(feature: feature, term: term),
            ),
          ),
      ],
      sources: [],
    );
