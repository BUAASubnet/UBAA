import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('阳光记录页使用独立时间且分类索引不冒充数据新鲜度', () async {
    var now = DateTime.utc(2026, 12, 7);
    const key = YgdkRecordsKey(classifyId: 42);
    final client = FakeBridgeSessionClient()
      ..remoteDynamicData[key] = const ReadResult<YgdkRecordsPage>(
        data: YgdkRecordsPage(
          content: <YgdkRecord>[],
          total: 0,
          page: 1,
          size: 20,
          hasMore: false,
        ),
        resolvedRoute: ConnectionMode.direct,
      );
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);
    final records = store.dynamicSlot<ReadResult<YgdkRecordsPage>>(key);

    await store.refreshCoreSlot(CoreSlotId.ygdk);
    final overviewTime = store.ygdk.value.updatedAt;
    expect(overviewTime, now);
    expect(records.value.updatedAt, isNull);

    now = now.add(const Duration(minutes: 10));
    await store.refreshDynamicSlot<ReadResult<YgdkRecordsPage>>(key);
    expect(client.fetchedDynamicSlots, [key]);
    expect(records.value.updatedAt, now);
    expect(store.ygdk.value.updatedAt, overviewTime);

    now = now.add(const Duration(minutes: 10));
    await store.refreshCoreSlot(CoreSlotId.ygdk);
    expect(store.ygdk.value.updatedAt, now);
    expect(records.value.updatedAt, now.subtract(const Duration(minutes: 10)));
  });

  test('本地日程变更通知只重算待办，进程内全量重载保留资料时间并标脏动态槽位', () async {
    final now = DateTime.utc(2026, 12, 7);
    final cachedAt = now.subtract(const Duration(days: 1));
    final client = FakeBridgeSessionClient()..mutationSeq = 7;
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);
    store.seedFromBootstrap(sampleBootstrapData(mutationSeq: 7));
    const key = YgdkRecordsKey(classifyId: 42);
    final dynamicSlot = store.dynamicSlot<ReadResult<YgdkRecordsPage>>(key);
    dynamicSlot.seed(
      const ReadResult<YgdkRecordsPage>(
        data: YgdkRecordsPage(
          content: <YgdkRecord>[],
          total: 0,
          page: 1,
          size: 20,
          hasMore: false,
        ),
      ),
      updatedAt: cachedAt,
    );
    store.campusProfile.seed(
      const UserSummary(username: 'fixture-user'),
      updatedAt: cachedAt,
    );
    client.localCoreData[CoreSlotId.campusProfile] = const UserSummary(
      username: 'fixture-user',
      displayName: '缓存资料',
    );
    var agendaRevision = 0;
    store.onExternalAgendaChanged = () => agendaRevision++;

    store.notifyAgendaChanged();
    await Future<void>.delayed(Duration.zero);
    expect(agendaRevision, 1);
    expect(dynamicSlot.value.stale, isFalse);

    await store.reloadAllLocalAndMarkDynamicStale();
    expect(dynamicSlot.value.stale, isTrue);
    expect(agendaRevision, 1);
    expect(store.campusProfile.value.data?.displayName, '缓存资料');
    expect(store.campusProfile.value.updatedAt, cachedAt);
  });

  test('导入 T2 时迟到的 T1 事件和当前学期回读不覆盖 T2', () async {
    const first = <BridgeCourseHubWeek>[
      BridgeCourseHubWeek(
        week: Week(
          startDate: '2026-09-07',
          endDate: '2026-09-13',
          term: 'T1',
          curWeek: true,
          serialNumber: 1,
          name: '第1周',
        ),
        schedule: WeeklySchedule(
          arrangedList: <CourseClass>[],
          code: 'T1',
          name: '',
          sectionTimes: <SectionTime>[],
        ),
      ),
    ];
    const second = <BridgeCourseHubWeek>[
      BridgeCourseHubWeek(
        week: Week(
          startDate: '2027-03-01',
          endDate: '2027-03-07',
          term: 'T2',
          curWeek: true,
          serialNumber: 1,
          name: '第1周',
        ),
        schedule: WeeklySchedule(
          arrangedList: <CourseClass>[],
          code: 'T2',
          name: '',
          sectionTimes: <SectionTime>[],
        ),
      ),
    ];
    const currentWeek = ReadResult<WeeklySchedule>(
      data: WeeklySchedule(
        arrangedList: <CourseClass>[],
        code: 'T1',
        name: '当前学期',
        sectionTimes: <SectionTime>[],
      ),
    );
    const currentWeeks = ReadResult<List<Week>>(data: <Week>[]);
    const currentGrades = ReadResult<GradeData>(
      data: GradeData(termCode: 'T1', grades: <Grade>[]),
    );
    final pause = AsyncPause();
    final client = FakeBridgeSessionClient()
      ..corePauseFor = ((id) =>
          id == CoreSlotId.importedSchedule ? pause : null)
      ..remoteImportedSchedules['T2'] = second
      ..localImportedSchedules['T1'] = first
      ..localImportedSchedules['T2'] = second;
    client.localCoreData.addAll({
      CoreSlotId.importedSchedule: first,
      CoreSlotId.scheduleWeek: currentWeek,
      CoreSlotId.scheduleWeeks: currentWeeks,
      CoreSlotId.grades: currentGrades,
    });
    final session = AppSession(
      configDir: '/tmp/ubaa-phase5-schedule',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'fixture-account',
          username: 'fixture-user',
        ),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final store = session.store;

    final importing = session.current.importScheduleTerm('T2');
    await pause.reached;
    await Future.wait([
      store.onResourceUpdated(
        'schedule_import',
        mutationSeq: 2,
        batchFinal: false,
        scopeKey: 'T2',
      ),
      store.reloadSqliteBackedFromLocalCache([
        CoreSlotId.scheduleWeek,
        CoreSlotId.scheduleWeeks,
        CoreSlotId.grades,
      ]),
    ]);
    expect(store.importedSchedule.value.data, second);
    expect(store.scheduleWeek.value.data, currentWeek);
    expect(store.scheduleWeeks.value.data, currentWeeks);
    expect(store.grades.value.data, currentGrades);

    pause.release();
    await importing;
    expect(client.importedScheduleRequests, ['T2']);
    await store.onResourceUpdated(
      'schedule_import',
      mutationSeq: 1,
      batchFinal: true,
      scopeKey: 'T1',
    );
    expect(store.importedSchedule.value.data, second);
    await store.reloadAllLocalAndMarkDynamicStale();
    expect(store.importedSchedule.value.data, second);
  });
}
