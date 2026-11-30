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
    final backend = FixtureRecordingBackend()..signedIn = true;
    final reminders = MemoryYgdkReminderStore();
    const account = 'student-fixture';
    await reminders.write(account, const YgdkReminderSettings(enabled: false));
    final permissions = MemoryPermissionGateway(
      initial: {
        PlatformPermission.photos: PlatformPermissionStatus.granted,
        PlatformPermission.camera: PlatformPermissionStatus.granted,
      },
    );
    await tester.pumpWidget(
      UbaaAppHost(
        preferenceValues: acceptedPrivacyPreferences(),
        backend: backend,
        reminderStore: reminders,
        photoPicker: const _PhotoPicker(),
        permissionGateway: permissions,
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
    final access = page.access;
    expect(flow.recordsReadback, same(access.recordsReadback));
    expect(access.recordsReadback, isNotNull, reason: 'recordsReadback');
    expect(flow.onReminderChanged, isNotNull);
    expect(access.loadReminder, isNotNull, reason: 'loadReminder');
    expect((await access.loadReminder!()).enabled, isFalse);
    expect(access.saveReminder, isNotNull, reason: 'saveReminder');
    const updated = YgdkReminderSettings(manualEnabled: true);
    await access.saveReminder!(updated);
    expect((await reminders.read(account)).manualEnabled, isTrue);
    expect(access.publishReminder, isNotNull, reason: 'publishReminder');
    expect(access.prepareSubmit, isNotNull, reason: 'prepareSubmit');
    final intent = await access.prepareSubmit!(
      const YgdkSubmitInput(
        action: YgdkSubmitAction(
          classifyId: 1,
          itemId: 2,
          eligibility: ActionEligibility.allowed,
        ),
        startTime: '2099-04-17 08:00',
        endTime: '2099-04-17 09:00',
        place: '合成操场',
        shareToSquare: false,
        photo: fixtureSafeHostPhoto,
      ),
    );
    expect(intent.operation, WriteOperation.ygdkSubmit);
    expect(backend.ygdkInput?.action.itemId, 2);

    expect(access.pickPhoto, isNotNull, reason: 'pickPhoto');
    expect(flow.onPickPhoto, same(access.pickPhoto));
    expect(await access.pickPhoto!(), same(fixtureSafeHostPhoto));
    expect(access.capturePhoto, isNotNull, reason: 'capturePhoto');
    expect(flow.onCapturePhoto, same(access.capturePhoto));
    expect(await access.capturePhoto!(), same(_PhotoPicker.captured));
    expect(permissions.requests, [
      PlatformPermission.photos,
      PlatformPermission.camera,
    ]);

    expect(access.refreshAfterWrite, isNotNull, reason: 'refreshAfterWrite');
    await access.refreshAfterWrite!(expectedRoute: ConnectionMode.webvpn);
    expect(backend.ygdkOverviewRoutes, [ConnectionMode.webvpn]);
    expect(backend.ygdkRecordReads.single.route, ConnectionMode.webvpn);
  });
}

final class _PhotoPicker implements PlatformPhotoPicker, PlatformPhotoCapture {
  const _PhotoPicker();

  static const captured = YgdkPhotoInput(
    bytes: [4, 5, 6],
    fileName: 'captured.jpg',
    mimeType: 'image/jpeg',
  );

  @override
  bool get isAvailable => true;

  @override
  bool get canCapturePhoto => true;

  @override
  Future<YgdkPhotoInput?> pickPhoto() async => fixtureSafeHostPhoto;

  @override
  Future<YgdkPhotoInput?> capturePhoto() async => captured;
}
