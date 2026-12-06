import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/recovery.dart' show widgetAccounts;
import 'package:ubaa_ui/src/features/libbook/detail_view.dart';
import 'package:ubaa_ui/src/features/libbook/reservation_flow.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../../support/host/recording_backend.dart';
import '../../support/host_harness.dart';

void main() {
  testWidgets('生产宿主将图书馆写入能力接到图书馆专属页', (tester) async {
    final accounts = await widgetAccounts(tester);
    final backend = FixtureRecordingBackend()..signedIn = true;
    await tester.pumpWidget(
      buildTestHost(
        backend: backend.adapter,
        localAccountStore: accounts,
        credentialVault: MemoryCredentialVault(),
        initialDestination: UiDestination.campus,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.libbook);

    final page = tester.widget<LibbookDetailView>(
      find.byType(LibbookDetailView),
    );
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(page.access, same(shell.loans.libbookAccess));
    final access = page.access;
    expect(access.reserve, isNotNull, reason: 'reserve');
    final reserve = await access.reserve!(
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
    expect(access.cancel, isNotNull, reason: 'cancel');
    final cancel = await access.cancel!(
      const LibbookCancelAction(
        bookingId: 'booking',
        page: 1,
        limit: 10,
        eligibility: ActionEligibility.allowed,
      ),
    );
    expect(cancel.operation, WriteOperation.libbookCancelBooking);
    expect(backend.writeOperations, <WriteOperation>[
      WriteOperation.libbookReserve,
      WriteOperation.libbookCancelBooking,
    ]);
    expect(page.onCancel, isNotNull);
    final flow = tester.widget<LibbookReservationFlow>(
      find.byType(LibbookReservationFlow),
    );
    expect(flow.onReserve, same(page.onReserve));
    expect(flow.onReserve, isNotNull);
  });
}
