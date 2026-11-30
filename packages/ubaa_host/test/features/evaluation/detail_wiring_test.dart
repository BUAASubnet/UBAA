import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_ui/src/features/evaluation/detail_view.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../../support/host/recording_backend.dart';

void main() {
  testWidgets('生产宿主将评教准备能力接到评教专属页', (tester) async {
    final backend = FixtureRecordingBackend()..signedIn = true;
    await tester.pumpWidget(
      UbaaAppHost(
        preferenceValues: acceptedPrivacyPreferences(),
        backend: backend,
        credentialVault: MemoryCredentialVault(),
        initialDestination: UiDestination.study,
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.evaluation);

    final page = tester.widget<EvaluationDetailView>(
      find.byType(EvaluationDetailView),
    );
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(page.access, same(shell.evaluationAccess));
    expect(page.access.prepareWrite, isNotNull, reason: 'prepareWrite');
    final intent = await page.access.prepareWrite!([
      const EvaluationSubmitTarget(
        rwid: 'task',
        wjid: 'questionnaire',
        kcdm: 'course',
      ),
    ]);
    expect(intent.operation, WriteOperation.evaluationSubmitCourses);
    expect(backend.evaluationTargets?.single.kcdm, 'course');
  });
}
