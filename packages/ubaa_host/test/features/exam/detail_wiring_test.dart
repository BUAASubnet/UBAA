import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_ui/src/features/exam/detail_view.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../../support/host/recording_backend.dart';

void main() {
  testWidgets('生产宿主将考试学期读取能力接到考试专属页', (tester) async {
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
    await openFeature(tester, FeatureId.exam);

    final page = tester.widget<ExamDetailView>(find.byType(ExamDetailView));
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(page.access, same(shell.examAccess));
    expect(page.access.loadTerms, isNotNull, reason: 'loadTerms');
    backend.resetReadCalls();
    await page.access.loadTerms!(true);
    expect(backend.queryCalls.map((call) => (call.feature, call.query.view)), [
      (FeatureId.exam, FeatureQueryView.examTerms),
    ]);
  });
}
