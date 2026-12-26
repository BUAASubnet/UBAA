import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../../support/host_harness.dart';

const _account = 'c1b2c3d4e5f678901234567890abcdef';

ReadResult<FinanceIncomes> _snapshot({required bool cached}) => ReadResult(
  data: FinanceIncomes(
    entries: [
      FinanceIncome(
        id: 'fixture-income',
        description: cached ? '合成旧补助' : '合成新补助',
        recordedDate: '2026-10-15',
        year: '2026',
        month: '10',
        paidCents: 10000,
      ),
    ],
    total: 1,
  ),
  resolvedRoute: cached ? ConnectionMode.webVpn : ConnectionMode.direct,
  evidence: DataEvidence(
    accountId: 'fixture',
    complete: true,
    fetchedAt: DateTime.utc(2026, 10, 15),
    origin: cached ? DataOrigin.persisted : DataOrigin.online,
    savedForOffline: true,
  ),
);

final class _FinanceClient extends FakeBridgeSessionClient {
  _FinanceClient() : super(accountId: _account);
  final fresh = Completer<ReadResult<FinanceIncomes>>();
  final reads = <String>[];

  @override
  Future<ReadResult<FinanceIncomes>?> readCachedFinance() async {
    reads.add('缓存');
    return _snapshot(cached: true);
  }

  @override
  Future<ReadResult<FinanceIncomes>> fetchFinanceIncomes() {
    reads.add('在线');
    return fresh.future;
  }
}

void main() {
  for (final offline in [false, true]) {
    testWidgets('校园页打开财务查询，先显示缓存，${offline ? '断网保留原记录' : '在线替换旧记录'}', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(500, 1200);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final client = _FinanceClient()..savedSession = true;
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(
            openClientFactory: () => client,
            accountClientFactory: (_, _) => client,
          ),
          localAccountStore: MemoryLocalAccountStore(
            initialAccount: const LocalAccount(id: _account, username: '合成账号'),
          ),
          initialDestination: UiDestination.campus,
        ),
      );
      await tester.pumpAndSettle();
      expect(client.reads, isEmpty);
      await tester.ensureVisible(find.text('财务查询'));
      await tester.tap(find.text('财务查询'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('合成旧补助'), findsOneWidget);
      expect(find.textContaining('（正在更新）'), findsOneWidget);
      if (offline) {
        client.fresh.completeError(
          const BackendException(UbaaErrorCode.networkError),
        );
      } else {
        client.fresh.complete(_snapshot(cached: false));
      }
      await tester.pumpAndSettle();
      expect(client.reads, ['缓存', '在线']);
      expect(find.text('合成旧补助'), offline ? findsOneWidget : findsNothing);
      expect(find.text('合成新补助'), offline ? findsNothing : findsOneWidget);
      expect(
        find.textContaining('离线记录'),
        offline ? findsOneWidget : findsNothing,
      );
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.text('财务查询'), findsOneWidget);
      expect(find.text('合成旧补助'), findsNothing);
      expect(find.text('合成新补助'), findsNothing);
    });
  }
}
