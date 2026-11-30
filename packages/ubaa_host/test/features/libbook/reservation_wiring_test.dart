import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/demo_backend.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_ui/src/features/libbook/detail_view.dart';
import 'package:ubaa_ui/src/features/libbook/reservation_flow.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

void main() {
  testWidgets('生产宿主将图书馆写入能力接到图书馆专属页', (tester) async {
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
        initialDestination: UiDestination.campus,
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.libbook);

    final page = tester.widget<LibbookDetailView>(
      find.byType(LibbookDetailView),
    );
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(page.access, same(shell.libbookAccess));
    expect(page.access.prepareReserve, isNotNull);
    expect(page.access.prepareCancel, isNotNull);
    expect(page.onCancel, isNotNull);
    final flow = tester.widget<LibbookReservationFlow>(
      find.byType(LibbookReservationFlow),
    );
    expect(flow.onReserve, same(page.onReserve));
    expect(flow.onReserve, isNotNull);
  });
}
