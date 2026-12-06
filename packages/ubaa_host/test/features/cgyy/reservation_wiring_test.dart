import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/src/features/cgyy/detail_view.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('生产宿主将研讨室能力接到研讨室专属页', (tester) async {
    final defaults = MemoryCgyyReservationDefaultsStore();
    const account = 'synthetic-account';
    await defaults.write(account, const CgyyReservationDefaults(theme: '上次主题'));
    final client = FakeBridgeSessionClient(accountId: account);
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(id: account, username: account),
        ),
        preferenceValues: acceptedPrivacyPreferences(),
        cgyyDefaultsStore: defaults,
        initialDestination: UiDestination.campus,
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.cgyy);

    final page = tester.widget<CgyyDetailView>(find.byType(CgyyDetailView));
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(page.access, same(shell.details.cgyyAccess));
    final access = page.access;
    expect(access.loadDefaults, isNotNull, reason: 'loadDefaults');
    expect((await access.loadDefaults!())?.theme, '上次主题');
    expect(access.saveDefaults, isNotNull, reason: 'saveDefaults');
    const updated = CgyyReservationDefaults(theme: '新主题');
    await access.saveDefaults!(updated);
    expect((await defaults.read(account))?.theme, updated.theme);
    expect(access.submit, isNotNull, reason: 'submit');
    expect(access.cancel, isNotNull, reason: 'cancel');
    expect(access.hangzhou?.loadCaptcha, isNotNull, reason: 'hangzhouCaptcha');
    expect(access.hangzhou?.submit, isNotNull, reason: 'hangzhouSubmit');
    expect(access.hangzhou?.cancel, isNotNull, reason: 'hangzhouCancel');
  });
}
