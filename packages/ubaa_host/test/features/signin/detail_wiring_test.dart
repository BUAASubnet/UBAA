import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/src/features/signin/detail_view.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('生产宿主将每日课程扫码和图片保存能力接到每日课程专属页', (tester) async {
    final client = FakeBridgeSessionClient(accountId: 'synthetic');
    final saver = _GallerySaver();
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'synthetic',
            username: 'synthetic',
          ),
        ),
        preferenceValues: acceptedPrivacyPreferences(),
        galleryImageSaver: saver,
        credentialVault: MemoryCredentialVault(),
        initialDestination: UiDestination.campus,
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.signin);

    final page = tester.widget<SigninDetailView>(find.byType(SigninDetailView));
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(page.access, same(shell.details.signinAccess));
    final access = page.access;
    expect(access.scan, isNotNull, reason: 'scan');
    expect(access.saveQr, isNotNull, reason: 'saveQr');
    final png = Uint8List.fromList([1, 2, 3]);
    expect(await access.saveQr!(png, '合成签到图.png'), isTrue);
    expect(saver.saved, (png, '合成签到图.png'));
  });
}

final class _GallerySaver implements GalleryImageSaver {
  (Uint8List, String)? saved;

  @override
  bool get isAvailable => true;

  @override
  Future<GalleryImageSaveResult> save(
    Uint8List png, {
    required String name,
  }) async {
    saved = (png, name);
    return GalleryImageSaveResult.saved;
  }
}
