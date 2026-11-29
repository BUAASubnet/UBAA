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
    await tester.pumpWidget(
      UbaaAppHost(
        preferenceValues: acceptedPrivacyPreferences(),
        backend: _Backend(),
        credentialVault: MemoryCredentialVault(),
        initialDestination: UiDestination.campus,
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.signin);

    final page = tester.widget<SigninDetailView>(find.byType(SigninDetailView));
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(page.access, same(shell.signinAccess));
    expect(page.access.fetchQr, isNotNull);
    expect(page.access.checkStatus, isNotNull);
  });
}

final class _Backend
    implements UbaaBackend, SigninQrBackend, SigninReadbackBackend {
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
      feature == FeatureId.signin
      ? FeatureResult.success(
          details: [
            FeatureDetail(
              title: '合成课程',
              presentation: SigninPresentation(
                courseId: '课次',
                actionTarget: '课次',
                classBeginTime: '08:00',
                classEndTime: '09:40',
                signStatus: 0,
              ),
              actions: [
                SigninPerformAction(
                  scheduleId: '课次',
                  eligibility: ActionEligibility.allowed,
                ),
              ],
            ),
          ],
        )
      : const FeatureResult.empty();

  @override
  Future<FeatureResult> readSigninAfterWrite() async =>
      const FeatureResult.empty();

  @override
  Future<SigninQr> fetchSigninQr(String courseId, Duration offset) async =>
      SigninQr(content: '合成二维码', timestamp: 1700000000000);
}
