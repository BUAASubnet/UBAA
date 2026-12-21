import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart' show acceptedPrivacyPreferences;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../support/host/recording_backend.dart' show FixtureRecordingBackend;
import '../support/host_harness.dart';

void main() {
  testWidgets('生产宿主连接博雅签到隐私边界与照片权限', (tester) async {
    final backend = FixtureRecordingBackend();
    final vault = MemoryCredentialVault();
    final locations = MemoryLocationProvider(
      location: PlatformLocation(lat: 39.9, lng: 116.3),
    );
    const photo = YgdkPhotoInput(
      bytes: <int>[41, 13, 14],
      fileName: 'activity-41015.jpg',
      mimeType: 'image/jpeg',
    );
    final picker = MemoryPhotoPicker(photo: photo);
    final permissions = MemoryPermissionGateway(
      initial: <PlatformPermission, PlatformPermissionStatus>{
        PlatformPermission.foregroundLocation: PlatformPermissionStatus.granted,
        PlatformPermission.photos: PlatformPermissionStatus.granted,
      },
    );

    await tester.pumpWidget(
      buildTestHost(
        backend: backend.adapter,
        localAccountStore: MemoryLocalAccountStore(),
        preferenceValues: acceptedPrivacyPreferences(),
        credentialVault: vault,
        photoPicker: picker,
        permissionGateway: permissions,
        locationProvider: locations,
      ),
    );
    await tester.pumpAndSettle();

    final login = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    login.onUsernameChanged('student-fixture');
    login.onPasswordChanged('fixture-password');
    login.onRememberPasswordChanged(true);
    login.onAutoLoginChanged(true);
    login.onSubmit();
    await tester.pump();
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(shell.user?.username, 'student-fixture');

    final signed = await shell.details.onBykcSign!(
      const BykcSignAction(
        courseId: 41003,
        kind: BykcSignKind.signIn,
        eligibility: ActionEligibility.allowed,
        requiresCoordinates: false,
      ),
    );
    expect(signed.operation, WriteOperation.bykcSignCourse);
    expect(locations.requestCount, 0);

    for (final kind in BykcSignKind.values) {
      await expectLater(
        shell.details.onBykcSign!(
          BykcSignAction(
            courseId: 41003,
            kind: kind,
            eligibility: ActionEligibility.allowed,
            requiresCoordinates: true,
          ),
        ),
        throwsA(
          isA<UiError>().having(
            (e) => e.code,
            'code',
            UbaaErrorCode.invalidInput,
          ),
        ),
      );
    }
    expect(locations.requestCount, 0);
    expect(permissions.requests, isEmpty);

    expect(await shell.details.ygdkAccess.pickPhoto!(), same(photo));
    expect(permissions.requests, <PlatformPermission>[
      PlatformPermission.photos,
    ]);
  });
}
