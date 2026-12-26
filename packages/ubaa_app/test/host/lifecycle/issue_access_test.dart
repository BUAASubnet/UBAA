import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/host/issue_access.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('只预览当前客户端已脱敏的请求，换号后拒绝交付快照', () async {
    final client = _Client();
    final session = AppSession(
      configDir: 'fixture',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'local',
          username: 'fixture-user',
        ),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final access = issueAccess(
      session.diagnostics,
      const DiagnosticReportExporter(operatingSystem: 'android'),
      session: session,
    );
    expect((await access.prepareFull!()).coverage, contains('仅含错误摘要'));
    client.masked = true;
    final preview = await access.prepareFull!();
    expect(preview.coverage, contains('1 条请求'));
    expect(preview.coverage, contains(' 至 '));
    expect(preview.coverage, contains('已淘汰 3 条'));
    await session.logout();
    expect(await preview.send(), contains('账号已变化'));
  });

  test('最近问题重建保留错误类别、可重试标记与路线', () {
    final diagnostics = LocalDiagnostics()
      ..setEnvironment(appVersion: '2.3.0', platform: 'ohos');
    final meter401 = diagnostics.record(
      operation: DiagnosticOperation.dormitoryRead,
      error: const UiErrorMapper().fromCore(
        CoreErrorPayload(
          code: UbaaErrorCode.permissionDenied,
          kind: UbaaErrorKind.upstream,
          retryable: false,
          resolvedRoute: ConnectionMode.direct,
          diagnostic: ErrorDiagnostic.parse(
            '{"source":"crates/ubaa_core/src/features/dormitory.rs:233","stage":"meter","reason":"http_unauthorized","status":401}',
          ),
        ),
      ),
    );
    final cacheBusy = diagnostics.record(
      operation: DiagnosticOperation.financeCache,
      error: const UiErrorMapper().fromCore(
        CoreErrorPayload(
          code: UbaaErrorCode.timeout,
          kind: UbaaErrorKind.internal,
          retryable: true,
          diagnostic: ErrorDiagnostic.parse(
            '{"source":"crates/ubaa_core/src/error/mod.rs:568","stage":"cache","reason":"cache_busy"}',
          ),
        ),
      ),
    );
    final access = issueAccess(
      diagnostics,
      const DiagnosticReportExporter(operatingSystem: 'android'),
    );

    final projected401 = access.lookup(meter401.issueId!)!;
    expect(projected401.details, containsAll(['应用版本：2.3.0', '系统：ohos']));
    expect(projected401.error.title, '学校服务拒绝访问');
    expect(projected401.error.kind, UbaaErrorKind.upstream);
    expect(projected401.error.retryable, isFalse);
    expect(projected401.error.resolvedRoute, ConnectionMode.direct);

    final projectedBusy = access.lookup(cacheBusy.issueId!)!;
    expect(projectedBusy.error.title, '本机缓存暂时繁忙');
    expect(projectedBusy.error.kind, UbaaErrorKind.internal);
    expect(projectedBusy.error.retryable, isTrue);
  });

  test('未开启请求记录时提示开启开关，且可按会话切换采集状态', () async {
    final client = _Client()
      ..masked = true
      ..records = const [];
    final session = AppSession(
      configDir: 'fixture',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'local',
          username: 'fixture-user',
        ),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final access = issueAccess(
      session.diagnostics,
      const DiagnosticReportExporter(operatingSystem: 'android'),
      session: session,
    );

    expect(access.rawCaptureEnabled!(), isTrue);
    expect(client.rawDiagnosticsEnabled(), isTrue);
    final enabledEmptyPreview = await access.prepareFull!();
    expect(enabledEmptyPreview.coverage, '当前没有请求记录，本次仅含错误摘要（0 条）。');

    access.setRawCaptureEnabled!(false);
    expect(access.rawCaptureEnabled!(), isFalse);
    expect(client.rawDiagnosticsEnabled(), isFalse);
    final disabledPreview = await access.prepareFull!();
    expect(
      disabledPreview.coverage,
      '当前已关闭请求记录，本次仅含错误摘要（0 条）。如需附带脱敏请求，请先在诊断信息中开启开关并复现问题。',
    );

    access.setRawCaptureEnabled!(true);
    expect(access.rawCaptureEnabled!(), isTrue);
    expect(client.rawDiagnosticsEnabled(), isTrue);
  });
}

class _Client extends FakeBridgeSessionClient {
  bool masked = false;
  List<Map<String, Object?>> records = [
    {'started_at_unix_ms': 1797000000000},
  ];
  @override
  Future<String> exportRawDiagnostics() async => jsonEncode({
    'enabled': rawDiagnosticsEnabled(),
    'redacted': masked,
    'dropped_records': 3,
    'records': records,
  });
}
