import 'package:flutter_test/flutter_test.dart';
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
    final backend = DemoBackend(loginDelay: Duration.zero);
    await tester.runAsync(
      () => backend.login(
        const LoginInput(username: 'fixture', password: 'fixture'),
      ),
    );
    await tester.pumpWidget(
      UbaaAppHost(
        preferenceValues: acceptedPrivacyPreferences(),
        backend: backend,
        credentialVault: MemoryCredentialVault(),
        initialDestination: UiDestination.study,
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.grades);

    final page = tester.widget<GradesDetailView>(find.byType(GradesDetailView));
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(page.access, same(shell.gradesAccess));
    expect(page.access.loadAllGrades, isNotNull);
  });
}
