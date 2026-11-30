import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_ui/src/features/signin/detail_view.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

void main() {
  testWidgets('生产宿主将每日课程二维码能力接到每日课程专属页', (tester) async {
    final backend = _Backend();
    final saver = _GallerySaver();
    await tester.pumpWidget(
      UbaaAppHost(
        preferenceValues: acceptedPrivacyPreferences(),
        backend: backend,
        galleryImageSaver: saver,
        credentialVault: MemoryCredentialVault(),
        initialDestination: UiDestination.campus,
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.signin);

    final page = tester.widget<SigninDetailView>(find.byType(SigninDetailView));
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(page.access, same(shell.signinAccess));
    final access = page.access;
    expect(access.fetchQr, isNotNull, reason: 'fetchQr');
    expect(await access.fetchQr!('课次', const Duration(seconds: 3)), '合成二维码');
    expect(backend.qrRead, ('课次', const Duration(seconds: 3)));
    expect(access.checkStatus, isNotNull, reason: 'checkStatus');
    expect(await access.checkStatus!('课次'), isTrue);
    expect(backend.statusReads, 1);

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

final class _Backend
    implements UbaaBackend, SigninQrBackend, SigninReadbackBackend {
  (String, Duration)? qrRead;
  int statusReads = 0;

  @override
  Future<AuthStatus> authStatus() async => AuthStatus.signedIn;

  @override
  Future<UserSummary?> userInfo() async =>
      const UserSummary(username: 'synthetic');

  @override
  Future<void> prepareLogin(RoutePolicy policy) async {}

  @override
  Future<void> login(LoginInput input) async {}

  @override
  Future<void> logout() async {}

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async =>
      feature == FeatureId.signin ? _result(0) : const FeatureResult.empty();

  FeatureResult _result(int signStatus) => FeatureResult.success(
    details: [
      FeatureDetail(
        title: '合成课程',
        presentation: SigninPresentation(
          courseId: '课次',
          actionTarget: '课次',
          classBeginTime: '08:00',
          classEndTime: '09:40',
          signStatus: signStatus,
        ),
        actions: [
          SigninPerformAction(
            scheduleId: '课次',
            eligibility: ActionEligibility.allowed,
          ),
        ],
      ),
    ],
  );

  @override
  Future<FeatureResult> readSigninAfterWrite() async {
    statusReads++;
    return _result(1);
  }

  @override
  Future<SigninQr> fetchSigninQr(String courseId, Duration offset) async {
    qrRead = (courseId, offset);
    return const SigninQr(content: '合成二维码', timestamp: 1700000000000);
  }
}
