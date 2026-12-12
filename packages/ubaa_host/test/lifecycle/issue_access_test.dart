import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_host/src/issue_access.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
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
}

class _Client extends FakeBridgeSessionClient {
  bool masked = false;
  @override
  Future<String> exportRawDiagnostics() async => jsonEncode({
    'redacted': masked,
    'dropped_records': 3,
    'records': [
      {'started_at_unix_ms': 1797000000000},
    ],
  });
}
