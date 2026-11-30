import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/lock_display.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_ui/src/features/cgyy/detail_view.dart';
import 'package:ubaa_ui/src/features/cgyy/reservation_flow.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

void main() {
  testWidgets('生产宿主将研讨室能力接到研讨室专属页', (tester) async {
    final defaults = MemoryCgyyReservationDefaultsStore();
    const account = 'synthetic-account';
    await defaults.write(account, const CgyyReservationDefaults(theme: '上次主题'));
    await tester.pumpWidget(
      UbaaAppHost(
        preferenceValues: acceptedPrivacyPreferences(),
        backend: SyntheticLockBackend(),
        cgyyDefaultsStore: defaults,
        initialDestination: UiDestination.campus,
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.cgyy);

    final page = tester.widget<CgyyDetailView>(find.byType(CgyyDetailView));
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final flow = tester.widget<CgyyReservationFlow>(
      find.byType(CgyyReservationFlow),
    );
    expect(page.access, same(shell.cgyyAccess));
    final access = page.access;
    expect(access.openLockDisplay, isNotNull, reason: 'openLockDisplay');
    expect(access.readLockDisplay, isNotNull, reason: 'readLockDisplay');
    expect(flow.formContext.loadPurposes, same(access.loadPurposes));
    expect(access.loadPurposes, isNotNull, reason: 'loadPurposes');
    expect(access.loadDefaults, isNotNull, reason: 'loadDefaults');
    expect((await access.loadDefaults!())?.theme, '上次主题');
    expect(access.saveDefaults, isNotNull, reason: 'saveDefaults');
    const updated = CgyyReservationDefaults(theme: '新主题');
    await access.saveDefaults!(updated);
    expect((await defaults.read(account))?.theme, updated.theme);
    expect(access.prepareCancel, isNotNull, reason: 'prepareCancel');
    expect(access.prepareSubmit, isNotNull, reason: 'prepareSubmit');
  });
}
