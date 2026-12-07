import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/src/features/agenda/view.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

const _localAccountHexId = 'a1b2c3d4e5f678901234567890abcdef';

final class _FakeAgendaBackend implements AgendaBackend {
  final List<String> openedAccounts = <String>[];
  Completer<void>? openGate;
  bool active = false;
  int queryCalls = 0;

  @override
  Future<void> openAccount(String accountId) async {
    openedAccounts.add(accountId);
    if (openGate != null) {
      await openGate!.future;
    }
    active = true;
  }

  @override
  Future<void> deactivate() async {
    active = false;
  }

  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async {
    queryCalls++;
    if (!active) {
      throw const AgendaException(AgendaFailure.inactive);
    }
    return AgendaQueryResult(entries: const [], sources: const []);
  }

  Future<bool> syncEnabled() async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('日程 store 使用 32 位 hex 本机账号 ID 激活，并在打开后通过 liveState 响应刷新', (
    tester,
  ) async {
    final openGate = Completer<void>();
    final weeksGate = Completer<void>();
    final agendaBackend = _FakeAgendaBackend()..openGate = openGate;
    late final FakeBridgeSessionClient client;
    client = FakeBridgeSessionClient(accountId: _localAccountHexId)
      ..savedSession = true
      ..fakeAgendaBackend = agendaBackend
      ..localCoreData[CoreSlotId.scheduleTerms] = const FeatureResult.empty()
      ..remoteCoreData[CoreSlotId.scheduleTerms] = const FeatureResult.success(
        summary: '1个学期',
        details: [
          FeatureDetail(
            title: '2026年秋季',
            presentation: TermPresentation(
              code: '2026-2027-1',
              selected: true,
              index: 0,
            ),
          ),
        ],
      )
      ..onFetchCoreSlot = (id, _, _) async {
        if (id == CoreSlotId.scheduleWeeks) {
          await weeksGate.future;
          return const FeatureResult.success(
            summary: '1个教学周',
            details: [
              FeatureDetail(
                title: '第1周',
                presentation: WeekPresentation(
                  requestTerm: '2026-2027-1',
                  responseTerm: '2026-2027-1',
                  number: 1,
                  current: true,
                  startDate: '2026-09-21',
                  endDate: '2026-09-27',
                ),
              ),
            ],
          );
        }
        return client.remoteCoreData[id];
      };
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(
        id: _localAccountHexId,
        username: '22371234',
      ),
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: accounts,
        credentialVault: MemoryCredentialVault(),
        preferenceValues: acceptedPrivacyPreferences(),
        initialDestination: UiDestination.agenda,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(agendaBackend.openedAccounts, [_localAccountHexId]);
    final shellBefore = tester.widget<UbaaMainShell>(
      find.byType(UbaaMainShell),
    );
    expect(shellBefore.details.agenda.liveState, isNotNull);

    openGate.complete();
    weeksGate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    final agenda = tester.widget<AgendaView>(find.byType(AgendaView));
    expect(agenda.term, '2026-2027-1');
    expect(find.text('日程读取失败，原数据已保留'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
