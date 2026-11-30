import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_test_support/lock_display.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_ui/src/features/cgyy/detail_view.dart';
import 'package:ubaa_ui/src/features/cgyy/reservation_flow.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

void main() {
  testWidgets('生产宿主将研讨室能力接到研讨室专属页', (tester) async {
    await tester.pumpWidget(
      UbaaAppHost(
        preferenceValues: acceptedPrivacyPreferences(),
        backend: SyntheticLockBackend(),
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
    expect(page.access.openLockDisplay, isNotNull);
    expect(page.access.readLockDisplay, isNotNull);
    expect(flow.formContext.loadPurposes, same(page.access.loadPurposes));
    expect(flow.formContext.loadPurposes, isNotNull);
  });
}
