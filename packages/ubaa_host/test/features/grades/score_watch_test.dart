import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/coordinators/grade_score_watch.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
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
    final watch = HostGradeScoreWatch(
      session: session,
      store: MemoryGradeScoreStore(),
      onChanged: () {},
    );
    addTearDown(watch.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    client.remoteCoreData[CoreSlotId.scheduleTerms] =
        const FeatureResult.empty();
    const stats = GraduateGradeStatistics(gpaCredits: 1, averageCredits: 1);
    FeatureResult scores(
      String score, {
      bool complete = true,
      DataOrigin origin = DataOrigin.online,
    }) => FeatureResult.success(
      evidence: DataEvidence(
        accountId: 'id',
        origin: origin,
        fetchedAt: now,
        complete: complete,
        savedForOffline: true,
      ),
      resolvedRoute: ConnectionMode.direct,
      overview: GraduateGradesOverview(
        grades: [
          for (final term in ['term', 'other'])
            GradePresentation(
              termCode: term,
              courseName: '合成课程',
              courseCode: 'course',
              score: score,
            ),
        ],
        terms: const [
          GraduateGradeTerm(code: 'term', name: '合成学期', statistics: stats),
          GraduateGradeTerm(code: 'other', name: '另一学期', statistics: stats),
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
}

class _GraduateClient extends FakeBridgeSessionClient {
  final baselineDegrees = <StudentKind?>[];

  @override
  Future<GradeScoreBaseline?> updateGradeScoreBaseline({
    required GradeScoreBaseline latest,
    GradeScoreBaseline? legacy,
    StudentKind? degree,
  }) {
    baselineDegrees.add(degree);
    return super.updateGradeScoreBaseline(
      latest: latest,
      legacy: legacy,
      degree: degree,
    );
  }

  @override
  Future<AccountScope> accountScope() async =>
      const AccountScope(academic: StudentKind.graduate);
}
