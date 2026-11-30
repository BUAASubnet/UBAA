import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_ui/src/features/ygdk/detail_view.dart';
import 'package:ubaa_ui/src/features/ygdk/home_flow.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../../support/host/fakes.dart' show fixtureSafeHostPhoto;
import '../../support/host/recording_backend.dart';

void main() {
  testWidgets('生产宿主将阳光打卡能力接到阳光打卡专属页', (tester) async {
    await tester.pumpWidget(
      UbaaAppHost(
        preferenceValues: acceptedPrivacyPreferences(),
        backend: FixtureRecordingBackend()..signedIn = true,
        photoPicker: MemoryPhotoPicker(photo: fixtureSafeHostPhoto),
        permissionGateway: MemoryPermissionGateway(),
        credentialVault: MemoryCredentialVault(),
        initialDestination: UiDestination.campus,
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.ygdk);

    final page = tester.widget<YgdkDetailView>(find.byType(YgdkDetailView));
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final flow = tester.widget<YgdkHomeFlow>(find.byType(YgdkHomeFlow));
    expect(page.access, same(shell.ygdkAccess));
    expect(flow.recordsReadback, same(page.access.recordsReadback));
    expect(flow.recordsReadback, isNotNull);
    expect(flow.onReminderChanged, isNotNull);
    expect(page.access.pickPhoto, isNotNull);
    expect(flow.onPickPhoto, same(page.access.pickPhoto));
  });
}
