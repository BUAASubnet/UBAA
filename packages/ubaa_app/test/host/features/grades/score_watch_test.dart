import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/host/coordinators/grade_score_watch.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('研究生无唯一当前学期时从成绩总览记录基线与分数变化', () async {
    final client = _GraduateClient();
    var now = DateTime.utc(2026, 12, 8);
    final session = AppSession(
      configDir: '/tmp/ubaa-graduate-grade-watch',
      now: () => now,
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final watch = HostGradeScoreWatch(session: session, onChanged: () {});
    addTearDown(watch.dispose);
    client.remoteCoreData[CoreSlotId.scheduleTerms] =
        const ReadResult<List<Term>>(data: <Term>[]);
    const stats = GradeStatistics(gpaCredits: 1, averageCredits: 1);
    ReadResult<GradeOverview> scores(
      String score, {
      bool complete = true,
      DataOrigin origin = DataOrigin.online,
    }) => ReadResult<GradeOverview>(
      evidence: DataEvidence(
        accountId: 'id',
        origin: origin,
        fetchedAt: now,
        complete: complete,
        savedForOffline: true,
      ),
      resolvedRoute: ConnectionMode.direct,
      data: GradeOverview(
        graduate: true,
        grades: [
          for (final term in ['term', 'other'])
            Grade(
              termCode: term,
              courseName: '合成课程',
              courseCode: 'course',
              score: score,
            ),
        ],
        terms: const [
          GradeTermStatistics(
            termCode: 'term',
            termName: '合成学期',
            statistics: stats,
          ),
          GradeTermStatistics(
            termCode: 'other',
            termName: '另一学期',
            statistics: stats,
          ),
        ],
        statistics: stats,
      ),
    );
    const key = GradesOverviewKey();
    client.remoteDynamicData[key] = scores('80');
    await watch.check(forceRefresh: true);
    expect(client.fetchedDynamicSlots, [key]);
    expect(client.gradeChecks, ['term', 'other']);
    for (final term in ['term', 'other']) {
      client.gradeNotices[term] = GradeScoreNotice(
        termCode: term,
        termName: term,
        route: ConnectionMode.direct,
        changes: const [
          ChangedGradeScore(courseName: '合成课程', oldScore: '80', newScore: '90'),
        ],
      );
    }
    client.remoteDynamicData[key] = scores('90');
    await watch.check();
    expect(client.fetchedDynamicSlots, [key]);
    for (final rejected in [
      scores('85', complete: false),
      scores('86', origin: DataOrigin.persisted),
    ]) {
      client.remoteDynamicData[key] = rejected;
      await watch.check(forceRefresh: true);
      expect(watch.notice, isNull);
    }
    client.remoteDynamicData[key] = scores('90');
    now = now.add(const Duration(minutes: 31));
    await watch.check();
    expect(client.fetchedDynamicSlots, [key, key, key, key]);
    expect(watch.notice?.changes.single.newScore, '90');
    expect(watch.notice?.termCode, 'term');
    watch.consumeNotice();
    expect(watch.notice?.termCode, 'other');
    expect(watch.notice?.changes.single.newScore, '90');
    watch.consumeNotice();
    expect(watch.notice, isNull);
  });

  test('前台恢复时若首页仍在重验则延迟成绩检查，首页空闲则立即检查', () async {
    final client = _GraduateClient();
    var now = DateTime.utc(2026, 12, 8);
    final session = AppSession(
      configDir: '/tmp/ubaa-grade-watch-resume-defer',
      now: () => now,
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    const key = GradesOverviewKey();
    const stats = GradeStatistics(gpaCredits: 1, averageCredits: 1);
    client.remoteDynamicData[key] = ReadResult<GradeOverview>(
      evidence: DataEvidence(
        accountId: 'id',
        origin: DataOrigin.online,
        fetchedAt: now,
        complete: true,
        savedForOffline: true,
      ),
      resolvedRoute: ConnectionMode.direct,
      data: const GradeOverview(
        graduate: true,
        grades: [
          Grade(
            termCode: 'term',
            courseName: '合成课程',
            courseCode: 'course',
            score: '90',
          ),
        ],
        terms: [
          GradeTermStatistics(
            termCode: 'term',
            termName: '合成学期',
            statistics: stats,
          ),
        ],
        statistics: stats,
      ),
    );
    final watch = HostGradeScoreWatch(
      session: session,
      autoCheckAllowed: () => true,
      onChanged: () {},
    );
    addTearDown(watch.dispose);

    HomeState buildHome({required bool busy, required bool projected}) =>
        HomeState(
          now: now,
          schedule: const HomeScheduleState(
            date: '2026-12-08',
            slot: SlotState<ReadResult<BridgeTodaySchedule>>(
              data: ReadResult<BridgeTodaySchedule>(
                data: BridgeTodaySchedule(
                  classes: <TodayClass>[],
                  date: '2026-12-08',
                ),
              ),
            ),
          ),
          todos: const [],
          projected: projected,
          busy: busy,
          offline: false,
        );

    // 1. 首次首页空闲时触发检查。
    watch.onHomeReady(buildHome(busy: false, projected: true));
    await Future<void>.delayed(Duration.zero);
    expect(client.fetchedDynamicSlots, [key]);

    // 超过成绩槽 staleTime 后，前台恢复时首页正忙（重验中）-> 延迟检查。
    now = now.add(const Duration(minutes: 31));
    watch.onForegroundResumed(buildHome(busy: true, projected: true));
    await Future<void>.delayed(Duration.zero);
    expect(client.fetchedDynamicSlots, [key]);

    // 首页重验完成且 projected=true -> 自动触发检查。
    watch.onHomeReady(buildHome(busy: false, projected: true));
    await Future<void>.delayed(Duration.zero);
    expect(client.fetchedDynamicSlots, [key, key]);

    // 2. 再次超过 staleTime，前台恢复时首页已空闲 -> 立即触发检查。
    now = now.add(const Duration(minutes: 31));
    watch.onForegroundResumed(buildHome(busy: false, projected: true));
    await Future<void>.delayed(Duration.zero);
    expect(client.fetchedDynamicSlots, [key, key, key]);
  });

  test('启动、前台恢复与打开成绩前消费后台成绩事件并入前台基线，零双通知零丢红点', () async {
    final client = _GraduateClient();
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-bg-grade-merge',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);

    // 1. 无 notif_key.<id> 时不调用 consumeBackgroundGradeEvents。
    var changedCount = 0;
    final watchNoKey = HostGradeScoreWatch(
      session: session,
      onChanged: () => changedCount++,
    );
    addTearDown(watchNoKey.dispose);
    await Future<void>.delayed(Duration.zero);
    expect(client.consumedBackgroundGradeEventCalls, isEmpty);
    expect(watchNoKey.notice, isNull);

    // 2. 存在 notif_key.<id> 且后台已发现新成绩 -> 启动即消费并呈现红点，后续在线检查不重复提醒。
    await accounts.secrets.readOrCreateNotificationKeyBase64();
    const bgNotice = GradeScoreNotice(
      termCode: '2026-2027-1',
      termName: '2026秋',
      route: ConnectionMode.direct,
      changes: [
        ChangedGradeScore(courseName: '分布式系统', oldScore: null, newScore: '96'),
      ],
    );
    client.pendingBackgroundGradeEvents.add(bgNotice);
    final grantRevBefore = session.current.backgroundGrantRevision.value;

    final watch = HostGradeScoreWatch(
      session: session,
      onChanged: () => changedCount++,
    );
    addTearDown(watch.dispose);
    await watch.consumeBackgroundEvents();
    expect(client.consumedBackgroundGradeEventCalls, hasLength(1));
    expect(
      client.consumedBackgroundGradeEventCalls.single.configDir,
      '/tmp/ubaa-bg-grade-merge',
    );
    expect(client.consumedBackgroundGradeEventCalls.single.accountId, 'id');
    expect(client.consumedBackgroundGradeEventCalls.single.keyLength, 32);
    expect(watch.notice?.termCode, '2026-2027-1');
    expect(watch.notice?.changes.single.newScore, '96');
    expect(changedCount, greaterThan(0));
    expect(
      session.current.backgroundGrantRevision.value,
      greaterThan(grantRevBefore),
    );

    // 再次在线 check()：因后台事件已合并入前台基线（gradeNotices 为空），不产生双通知。
    const stats = GradeStatistics(gpaCredits: 1, averageCredits: 1);
    client.remoteDynamicData[const GradesOverviewKey()] =
        ReadResult<GradeOverview>(
          evidence: DataEvidence(
            accountId: 'id',
            origin: DataOrigin.online,
            fetchedAt: DateTime.utc(2026, 12, 8),
            complete: true,
            savedForOffline: true,
          ),
          resolvedRoute: ConnectionMode.direct,
          data: const GradeOverview(
            graduate: true,
            grades: [
              Grade(
                termCode: '2026-2027-1',
                courseName: '分布式系统',
                courseCode: 'CS501',
                score: '96',
              ),
            ],
            terms: [
              GradeTermStatistics(
                termCode: '2026-2027-1',
                termName: '2026秋',
                statistics: stats,
              ),
            ],
            statistics: stats,
          ),
        );
    final grantRevBeforeOnline = session.current.backgroundGrantRevision.value;
    await watch.check(forceRefresh: true);
    // 前台基线写入后递增 backgroundGrantRevision 触发 seed_grade_baselines 同步。
    expect(
      session.current.backgroundGrantRevision.value,
      greaterThan(grantRevBeforeOnline),
    );
    // 消费唯一一次红点后为空，无双通知。
    watch.consumeNotice();
    expect(watch.notice, isNull);

    // 3. 恢复前台时再次消费新到达的后台事件。
    client.pendingBackgroundGradeEvents.add(
      const GradeScoreNotice(
        termCode: '2026-2027-1',
        termName: '2026秋',
        route: ConnectionMode.webVpn,
        changes: [
          ChangedGradeScore(
            courseName: '计算机体系结构',
            oldScore: null,
            newScore: '92',
          ),
        ],
      ),
    );
    watch.onForegroundResumed();
    await watch.consumeBackgroundEvents();
    expect(watch.notice?.changes.single.courseName, '计算机体系结构');
  });
}

class _GraduateClient extends FakeBridgeSessionClient {
  @override
  Future<AccountScope> accountScope() async => const AccountScope(
    academic: StudentKind.graduate,
    campusPreference: CampusPreference.auto,
  );
}
