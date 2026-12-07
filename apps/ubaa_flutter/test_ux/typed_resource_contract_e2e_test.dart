import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'support/real_stack_app.dart';

void main() {
  test('真 FFI 续借使用快照校验字段，过期请求不发送第二次 POST', () async {
    final stack = await RealStackTestEnv.create();
    addTearDown(stack.dispose);
    final session = await _openSession(stack);
    addTearDown(session.dispose);
    final client = session.store.activeBridgeClient!;
    final loans = await client.fetchDynamicSlot(const LibraryLoansKey());
    final loan = (loans as List<LibraryLoan>).single;
    final request = LibraryLoanRenewRequest.fromLoan(loan);
    expect(request.dueDate, '2027-01-05 23:59:00');
    expect(request.renewTimes, 1);
    expect(request.canRenewTimes, 2);

    expect((await client.libraryLoanRenew(request)).success, isTrue);
    await expectLater(
      client.libraryLoanRenew(request),
      throwsA(
        isA<BackendException>().having(
          (error) => error.code,
          '错误码',
          UbaaErrorCode.operationConflict,
        ),
      ),
    );
    final post = stack.server.requests
        .where(
          (request) => Uri.parse(request.url).path.endsWith('/batch_renew'),
        )
        .single;
    expect(post.method, 'POST');
    expect(jsonDecode(post.bodyText), {
      'loanIds': ['fixture-loan'],
      'source': 1,
    });
  });

  test('真 FFI 按分类读取阳光打卡，研讨室详情从 SQLite 回填', () async {
    final stack = await RealStackTestEnv.create();
    addTearDown(stack.dispose);
    final session = await _openSession(stack);
    addTearDown(session.dispose);
    final client = session.store.activeBridgeClient!;
    const records = YgdkRecordsKey(classifyId: 42);
    expect(await client.fetchDynamicSlot(records), isA<FeatureResult>());
    final request = stack.server.requests
        .where(
          (request) => Uri.parse(request.url).path.endsWith('/Clockin/getList'),
        )
        .single;
    expect(Uri.parse(request.url).queryParameters['classify_id'], '42');
    expect(
      stack.server.requests.any((r) => r.url.contains('/Classify/getList')),
      isFalse,
    );

    const detail = CgyyOrderDetailKey(9);
    expect(detail.backing, ResourceBacking.sqliteBacked);
    expect(await client.fetchDynamicSlot(detail), isA<FeatureResult>());
    final requestCount = stack.server.requests.length;
    final local = await client.readLocalDynamicSlot(detail) as FeatureResult?;
    expect(local?.details, isNotEmpty);
    expect(local?.evidence?.origin, DataOrigin.persisted);
    expect(stack.server.requests, hasLength(requestCount));
  });
}

Future<AppSession> _openSession(RealStackTestEnv stack) async {
  final session = AppSession(
    configDir: '/未使用的仿真配置路径',
    bridge: LiveBridgeAdapter(configDirOverride: stack.configDir.path),
    localAccountStore: stack.localAccountStore,
    credentialVault: stack.credentialVault,
  );
  try {
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.login(
      const LoginInput(
        username: 'TEST-0001',
        password: 'fixture-password',
        rememberPassword: true,
      ),
      triggerStartupRevalidation: false,
    );
    return session;
  } on Object {
    session.dispose();
    rethrow;
  }
}
