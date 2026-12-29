import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('扫码明确未完成时返回附有问题编号的回执，保留实际路线', (tester) async {
    final client = _ScanClient();
    final log = LocalDiagnostics();
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'id',
            username: 'fixture-user',
          ),
        ),
        startupDiagnostics: log,
        preferenceValues: acceptedPrivacyPreferences(),
        qrScanner: MemoryQrScanner(value: 'PRIVATE'),
      ),
    );
    await tester.pumpAndSettle();
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final scan = shell.host.signin.scan!;
    final result = await scan('1', () async => true);
    expect(result?.success, isFalse);
    expect(result?.issue?.issueId, isNotNull);
    expect(result?.issue?.message, contains('核对签到状态'));
    final issue = log.records.singleWhere(
      (row) => row.writeOperation == WriteOperation.signinCommitScan,
    );
    expect(issue.code, UbaaErrorCode.businessRejected);
    expect(issue.route, ConnectionMode.webVpn);
    expect(log.exportText(), isNot(contains('PRIVATE')));
    expect(client.handle.calls, 1);
  });

  testWidgets('独立扫码签到不传入目标课程时跳过不匹配确认并直接提交', (tester) async {
    final client = _ScanClient()..handle.success = true;
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'id',
            username: 'fixture-user',
          ),
        ),
        preferenceValues: acceptedPrivacyPreferences(),
        qrScanner: MemoryQrScanner(value: 'PRIVATE'),
      ),
    );
    await tester.pumpAndSettle();
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    var confirmed = false;
    final result = await shell.host.signin.scan!(null, () async {
      confirmed = true;
      return false;
    });
    expect(confirmed, isFalse);
    expect(result?.success, isTrue);
    expect(client.handle.calls, 1);
  });

  testWidgets('扫码成功但刷新超时仍返回成功，错误详情指向读回阶段', (tester) async {
    final client = _ScanClient()..handle.success = true;
    final log = LocalDiagnostics();
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'local',
            username: 'fixture-user',
          ),
        ),
        startupDiagnostics: log,
        preferenceValues: acceptedPrivacyPreferences(),
        qrScanner: MemoryQrScanner(value: 'PRIVATE'),
      ),
    );
    await tester.pumpAndSettle();
    client.onFetchCoreSlot = (id, _, _) async =>
        throw const BackendException(UbaaErrorCode.timeout);
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final result = await shell.host.signin.scan!('1', () async => true);
    expect(result?.success, isTrue);
    final event = log.records.singleWhere(
      (r) => r.issueId == result?.issue?.issueId,
    );
    expect(event.operation, DiagnosticOperation.readback);
    expect(event.code, UbaaErrorCode.timeout);
    expect(client.handle.calls, 1);
  });

  testWidgets('扫码提交结果未知仅刷新一次，核对失败保留原始编号', (tester) async {
    final client = _ScanClient()..handle.unknown = true;
    final log = LocalDiagnostics();
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'local',
            username: 'fixture-user',
          ),
        ),
        startupDiagnostics: log,
        preferenceValues: acceptedPrivacyPreferences(),
        qrScanner: MemoryQrScanner(value: 'PRIVATE'),
      ),
    );
    await tester.pumpAndSettle();
    var reads = 0;
    client.onFetchCoreSlot = (id, _, _) async {
      if (id == CoreSlotId.signinToday) reads++;
      throw const BackendException(UbaaErrorCode.timeout);
    };
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    await expectLater(
      shell.host.signin.scan!('1', () async => true),
      throwsA(
        isA<UiError>().having(
          (e) => e.code,
          '原始错误',
          UbaaErrorCode.outcomeUnknown,
        ),
      ),
    );
    expect(client.handle.calls, 1);
    expect(reads, 1);
    final events = log.records.where(
      (r) => r.writeOperation == WriteOperation.signinCommitScan,
    );
    expect(events, hasLength(2));
    expect(events.last.operation, DiagnosticOperation.readback);
    expect(events.last.relatedIssueId, events.first.issueId);
  });

  testWidgets('每日课程通过宿主调用注入的扫码能力并刷新状态', (tester) {
    return withClock(Clock.fixed(DateTime.utc(2026, 11, 19, 0, 10)), () async {
      var committed = false;
      final client = FakeBridgeSessionClient(accountId: 'synthetic');
      client.onFetchCoreSlot = (id, _, _) async {
        if (id != CoreSlotId.signinToday) return client.defaultCoreValue(id);
        return _signinResult(committed ? 1 : 0);
      };
      client.remoteCoreData[CoreSlotId.signinToday] = _signinResult(0);
      final scanner = MemoryQrScanner(value: '合成的相机识别内容');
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
          qrScanner: scanner,
          initialDestination: UiDestination.study,
        ),
      );
      await tester.pumpAndSettle();
      await openFeature(tester, FeatureId.signin);
      await tester.pumpAndSettle();

      committed = true;
      await tester.tap(find.widgetWithText(FilledButton, '上课'));
      await tester.pumpAndSettle();
      if (find.text('课程信息与当前页面不一致，仍要继续上课签到吗？').evaluate().isNotEmpty) {
        await tester.tap(find.widgetWithText(FilledButton, '继续上课'));
        await tester.pumpAndSettle();
      }

      expect(scanner.scanCount, 1);
      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      final row = shell.host.store!.signinToday.value.data!.data.single;
      expect(row.signStatus, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

ReadResult<List<SigninClass>> _signinResult(int signStatus) =>
    ReadResult<List<SigninClass>>(
      resolvedRoute: ConnectionMode.direct,
      data: [
        SigninClass(
          courseId: '1',
          courseName: '合成课程',
          classBeginTime: '08:00',
          classEndTime: '09:40',
          signStatus: signStatus,
          signinTarget: '1',
          signinEligibility: signStatus == 1
              ? ActionEligibility.denied
              : ActionEligibility.allowed,
        ),
      ],
    );

class _ScanClient extends FakeBridgeSessionClient {
  final handle = _ScanHandle();
  @override
  Future<SigninScanHandle> prepareSigninScan() async => handle;
}

class _ScanHandle implements SigninScanHandle {
  int calls = 0;
  bool success = false;
  bool unknown = false;
  @override
  Future<ActionResult> commit(String qrContent) async {
    calls++;
    if (unknown) throw const BackendException(UbaaErrorCode.outcomeUnknown);
    return ActionResult(
      operation: WriteOperation.signinCommitScan,
      success: success,
      message: success ? '上课成功' : '上课未完成',
      resolvedRoute: ConnectionMode.webVpn,
    );
  }

  @override
  void cancel() {}
}
