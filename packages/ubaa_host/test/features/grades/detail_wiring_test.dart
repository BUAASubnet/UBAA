import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/demo_backend.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_ui/src/features/grades/detail_view.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

void main() {
  testWidgets('生产宿主将成绩聚合读取能力接到成绩专属页', (tester) async {
    final backend = _Backend();
    await tester.runAsync(
      () => backend.login(
        const LoginInput(username: 'fixture', password: 'fixture'),
      ),
    );
    final baseline = MemoryGradeScoreStore();
    await baseline.write(
      'fixture',
      ConnectionMode.webvpn,
      const GradeScoreBaseline(
        termCode: _term,
        termName: '合成学期',
        scores: [GradeScoreEntry(key: 'code:fixture-course', score: '80')],
      ),
    );
    await tester.pumpWidget(
      UbaaAppHost(
        preferenceValues: acceptedPrivacyPreferences(),
        backend: backend,
        credentialVault: MemoryCredentialVault(),
        gradeScoreStore: baseline,
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.grades);

    final page = tester.widget<GradesDetailView>(find.byType(GradesDetailView));
    UbaaMainShell shell() => tester.widget(find.byType(UbaaMainShell));
    final access = page.access;
    expect(access, same(shell().gradesAccess));
    expect(access.loadAllGrades, isNotNull, reason: 'loadAllGrades');
    final aggregate = await access.loadAllGrades!(true, (_) {});
    expect(aggregate.terms.single.code, _term);
    expect(access.checkRoute, ConnectionMode.webvpn, reason: 'checkRoute');
    expect(access.scoreNotice?.termCode, _term, reason: 'scoreNotice');
    final change = access.scoreNotice!.changes.single;
    expect((change.oldScore, change.newScore), ('80', '90'));
    expect(access.consumeNotice, isNotNull, reason: 'consumeNotice');
    access.consumeNotice!();
    await tester.pump();
    expect(shell().gradesAccess.scoreNotice, isNull);
  });
}

const _term = '2026-2027-1';

final class _Backend extends DemoBackend implements FeatureQueryBackend {
  _Backend() : super(loginDelay: Duration.zero);

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async => switch (query.view) {
    FeatureQueryView.gradesTerms ||
    FeatureQueryView.scheduleTerms => const FeatureResult.success(
      resolvedRoute: ConnectionMode.webvpn,
      details: [
        FeatureDetail(
          title: '合成学期',
          presentation: TermPresentation(code: _term, selected: true, index: 0),
        ),
      ],
    ),
    FeatureQueryView.summary when feature == FeatureId.grades =>
      const FeatureResult.success(
        resolvedRoute: ConnectionMode.webvpn,
        overview: GradesTermOverview(
          requestTerm: _term,
          termCode: _term,
          grades: [
            GradePresentation(
              courseName: '合成课程',
              courseCode: 'fixture-course',
              score: '90',
            ),
          ],
        ),
      ),
    _ => const FeatureResult.empty(),
  };
}
