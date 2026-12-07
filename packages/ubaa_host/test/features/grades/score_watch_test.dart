import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/coordinators/grade_score_watch.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('研究生无唯一当前学期时从成绩总览记录基线与分数变化', () async {
    final client = _GraduateClient();
    final session = AppSession(
      configDir: '/tmp/ubaa-graduate-grade-watch',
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
    FeatureResult scores(String score) => FeatureResult.success(
      resolvedRoute: ConnectionMode.direct,
      overview: GraduateGradesOverview(
        grades: [
          GradePresentation(
            termCode: 'term',
            courseName: '合成课程',
            courseCode: 'course',
            score: score,
          ),
        ],
        terms: const [
          GraduateGradeTerm(code: 'term', name: '合成学期', statistics: stats),
        ],
        statistics: stats,
      ),
    );
    const key = GradesOverviewKey();
    client.remoteDynamicData[key] = scores('80');
    await watch.check(forceRefresh: true);
    expect(client.fetchedDynamicSlots, [key]);
    expect(client.gradeScoreBaselines, isNotEmpty);
    client.remoteDynamicData[key] = scores('90');
    await watch.check(forceRefresh: true);
    expect(watch.notice?.changes.single.newScore, '90');
  });
}

class _GraduateClient extends FakeBridgeSessionClient {
  @override
  Future<AccountScope> accountScope() async =>
      const AccountScope(academic: StudentKind.graduate);
}
