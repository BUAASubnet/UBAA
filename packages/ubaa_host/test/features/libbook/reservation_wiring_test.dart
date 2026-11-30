import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_ui/src/features/libbook/detail_view.dart';
import 'package:ubaa_ui/src/features/libbook/reservation_flow.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../../support/host/recording_backend.dart';

void main() {
  testWidgets('生产宿主将图书馆写入能力接到图书馆专属页', (tester) async {
    final backend = FixtureRecordingBackend()..signedIn = true;
    await tester.pumpWidget(
      UbaaAppHost(
        preferenceValues: acceptedPrivacyPreferences(),
        backend: backend,
        credentialVault: MemoryCredentialVault(),
        initialDestination: UiDestination.campus,
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.libbook);

    final page = tester.widget<LibbookDetailView>(
      find.byType(LibbookDetailView),
    );
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(page.access, same(shell.libbookAccess));
    final access = page.access;
    expect(access.prepareReserve, isNotNull, reason: 'prepareReserve');
    final reserve = await access.prepareReserve!(
      const LibbookReserveAction(
        areaId: 'area',
        seatId: 'seat',
        day: '2099-01-02',
        segment: 'segment',
        startTime: '08:00',
        endTime: '09:00',
        eligibility: ActionEligibility.allowed,
      ),
    );
    expect(reserve.operation, WriteOperation.libbookReserve);
    expect(backend.libbookReservation?.seatId, 'seat');
    expect(access.prepareCancel, isNotNull, reason: 'prepareCancel');
    final cancel = await access.prepareCancel!(
      const LibbookCancelAction(
        bookingId: 'booking',
        page: 1,
        limit: 10,
        eligibility: ActionEligibility.allowed,
      ),
    );
    expect(cancel.operation, WriteOperation.libbookCancelBooking);
    expect(backend.libbookCancellationId, 'booking');
    expect(page.onCancel, isNotNull);
    final flow = tester.widget<LibbookReservationFlow>(
      find.byType(LibbookReservationFlow),
    );
    expect(flow.onReserve, same(page.onReserve));
    expect(flow.onReserve, isNotNull);
  });
}
