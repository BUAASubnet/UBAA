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
    final watch = HostGradeScoreWatch(
      session: session,
      store: MemoryGradeScoreStore(),
      onChanged: () {},
    );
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
    expect(client.gradeScoreBaselines, isNotEmpty);
    expect(client.baselineDegrees, [
      StudentKind.graduate,
      StudentKind.graduate,
    ]);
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
      store: MemoryGradeScoreStore(),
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
}

class _GraduateClient extends FakeBridgeSessionClient {
  final baselineDegrees = <StudentKind?>[];

  @override
  Future<GradeScoreBaseline?> updateGradeScoreBaseline({
    required GradeScoreBaseline latest,
    StudentKind? degree,
  }) {
    baselineDegrees.add(degree);
    return super.updateGradeScoreBaseline(latest: latest, degree: degree);
  }

  @override
  Future<AccountScope> accountScope() async => const AccountScope(
    academic: StudentKind.graduate,
    campusPreference: CampusPreference.auto,
  );
}
