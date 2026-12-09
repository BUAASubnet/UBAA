import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/recovery.dart' show widgetAccounts;
import 'package:ubaa_ui/src/features/ygdk/detail_view.dart';
import 'package:ubaa_ui/src/features/ygdk/home_flow.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../../support/host/fakes.dart' show fixtureSafeHostPhoto;
import '../../support/host/recording_backend.dart';
import '../../support/host_harness.dart';

void main() {
  testWidgets('生产宿主将阳光打卡能力接到阳光打卡专属页', (tester) async {
    final accounts = await widgetAccounts(tester);
    const account = 'fixture-user';
    final backend = FixtureRecordingBackend(accountId: account)
      ..signedIn = true;
    final reminders = MemoryYgdkReminderStore();
    await reminders.write(account, const YgdkReminderSettings(enabled: false));
    final permissions = MemoryPermissionGateway(
      initial: {
        PlatformPermission.photos: PlatformPermissionStatus.granted,
        PlatformPermission.camera: PlatformPermissionStatus.granted,
      },
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend.adapter,
        localAccountStore: accounts,
        reminderStore: reminders,
        photoPicker: const _PhotoPicker(),
        permissionGateway: permissions,
        credentialVault: MemoryCredentialVault(),
        initialDestination: UiDestination.campus,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.ygdk);

    final page = tester.widget<YgdkDetailView>(find.byType(YgdkDetailView));
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final flow = tester.widget<YgdkHomeFlow>(find.byType(YgdkHomeFlow));
    expect(page.access, same(shell.details.ygdkAccess));
    final access = page.access;
    expect(flow.onReminderChanged, isNotNull);
    expect(access.loadReminder, isNotNull, reason: 'loadReminder');
    expect((await access.loadReminder!()).enabled, isFalse);
    expect(access.saveReminder, isNotNull, reason: 'saveReminder');
    const updated = YgdkReminderSettings(manualEnabled: true);
    await access.saveReminder!(updated);
    expect((await reminders.read(account)).manualEnabled, isTrue);
    expect(access.submit, isNotNull, reason: 'submit');
    final result = await access.submit!(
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
    expect(result.operation, WriteOperation.ygdkSubmit);
    expect(backend.writeOperations, <WriteOperation>[
      WriteOperation.ygdkSubmit,
    ]);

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
