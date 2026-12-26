import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  late LocalDiagnostics diagnostics;
  late FakeBridgeSessionClient client;
  late AppSession session;
  setUp(() {
    diagnostics = LocalDiagnostics();
    client = _Client();
    session = AppSession(
      configDir: 'fixture',
      diagnostics: diagnostics,
      bridge: FakeBridgeAdapter(
        accountClientFactory: (_, _) => client,
        openClientFactory: () => client,
      ),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'local',
          username: 'fixture-user',
        ),
      ),
    );
    addTearDown(session.dispose);
  });

  test('并行失败和部分成功分别归属，单项导出仅含本次问题', () async {
    await session.bootstrap(triggerStartupRevalidation: false);
    client.onFetchCoreSlot = (id, _, _) async {
      if (id == CoreSlotId.grades) {
        return ReadResult<GradeData>(
          data: const GradeData(termCode: 'PRIVATE', grades: <Grade>[]),
          partialError: mapCoreError(code: UbaaErrorCode.parseError),
        );
      }
      throw const BackendException(
        UbaaErrorCode.timeout,
        resolvedRoute: ConnectionMode.webVpn,
        detail: 'PRIVATE',
      );
    };
    await Future.wait([
      for (final id in [CoreSlotId.grades, CoreSlotId.signinToday])
        session.store.refreshCoreSlot(
          id,
          forceRefresh: true,
          userInitiated: true,
        ),
    ]);
    final grades = session.store.grades.value.data!;
    expect(grades.data.termCode, 'PRIVATE');
    expect(grades.partialError?.issueId, isNotNull);
    final id = session.store.signinToday.value.issue!.issueId;
    expect(id, isNotNull);
    expect(diagnostics.records, hasLength(2));
    final row =
        (jsonDecode(diagnostics.exportText(issueId: id))['events'] as List)
            .single;
    expect(row['route'], ConnectionMode.webVpn.name);
    expect(row['feature'], 'signin');
    expect(row['latency_ms'], isNonNegative);
    expect(diagnostics.exportText(), isNot(contains('PRIVATE')));
  });

  test('校园指标局部失败只记录失败项，不保存金额或账号', () async {
    await session.bootstrap(triggerStartupRevalidation: false);
    client.onFetchCoreSlot = (_, _, _) async => CampusMetrics(
      networkBalance: CampusMetricValue(
        const CampusAmount(value: 'PRIVATE', unit: '元'),
        fetchedAt: DateTime.now(),
      ),
      cardBalance: CampusMetricFailure(
        'PRIVATE',
        fetchedAt: DateTime.now(),
        error: mapCoreError(code: UbaaErrorCode.timeout),
      ),
      unreadMail: null,
      borrowedBooks: null,
      cloudStorageRemaining: null,
    );
    await session.store.refreshCoreSlot(
      CoreSlotId.campusMetrics,
      userInitiated: true,
      forceRefresh: true,
    );
    final partial = session.store.campusMetrics.value.data!;
    final failed = partial.cardBalance as CampusMetricFailure;
    expect(failed.error!.issueId, isNotNull);
    expect(diagnostics.records.single.issueId, failed.error!.issueId);
    expect(diagnostics.exportText(), isNot(contains('PRIVATE')));
  });
  test('本地缓存异常附带类型和编号，不保留原始路径', () async {
    await session.bootstrap(triggerStartupRevalidation: false);
    await expectLater(
      session.current.cacheUsage(),
      throwsA(isA<UiError>().having((e) => e.issueId, '编号', isNotNull)),
    );
    expect(diagnostics.records.single.operation, DiagnosticOperation.cache);
    expect(diagnostics.exportText(), contains('cache_busy'));
    expect(diagnostics.exportText(), isNot(contains('PRIVATE')));
  });
  test('SPOC 提交结果未知透传诊断编号，不泄露文件信息或重发', () async {
    await session.bootstrap(triggerStartupRevalidation: false);
    var calls = 0;
    client.onWrite = (op) async {
      calls++;
      throw const BackendException(
        UbaaErrorCode.outcomeUnknown,
        detail: 'PRIVATE',
        resolvedRoute: ConnectionMode.webVpn,
        retryable: true,
      );
    };
    await expectLater(
      session.current.spocSubmitAssignment(
        action: const SpocSubmitAction(
          assignmentId: 'PRIVATE',
          courseId: 'PRIVATE',
          allowedExtensions: [],
        ),
        path: '/PRIVATE',
        name: 'PRIVATE',
      ),
      throwsA(
        isA<BackendException>().having((e) => e.issueId, '问题编号', isNotNull),
      ),
    );
    expect(calls, 1);
    final event = diagnostics.records.single;
    expect(event.writeOperation, WriteOperation.spocSubmitAssignment);
    expect(event.code, UbaaErrorCode.outcomeUnknown);
    expect(event.retryable, isFalse);
    expect(diagnostics.exportText(), isNot(contains('PRIVATE')));
  });
  test('登录错误展示编号与导出一致', () async {
    client.loginError = const BackendException(
      UbaaErrorCode.invalidCredentials,
    );
    await expectLater(
      session.login(
        const LoginInput(
          username: 'fixture-user',
          password: 'PRIVATE',
          rememberPassword: false,
          autoLogin: false,
        ),
      ),
      throwsA(isA<BackendException>()),
    );
    expect(session.error.value!.issueId, diagnostics.records.single.issueId);
    expect(diagnostics.records.single.operation, DiagnosticOperation.login);
    expect(diagnostics.exportText(), isNot(contains('PRIVATE')));
  });

  test('续借明确拒绝保留回执，结果未知不重放', () async {
    await session.bootstrap(triggerStartupRevalidation: false);
    var attempts = 0;
    client.onWrite = (op) async {
      if (++attempts == 1) {
        return ActionResult(operation: op, success: false, message: 'PRIVATE');
      }
      throw const BackendException(
        UbaaErrorCode.outcomeUnknown,
        resolvedRoute: ConnectionMode.direct,
      );
    };
    const target = LibraryLoanRenewRequest(loanId: 'PRIVATE');
    final rejected = await session.current.libraryLoanRenew(target);
    expect(rejected.success, isFalse);
    expect(rejected.issue?.issueId, diagnostics.records.single.issueId);
    expect(rejected.issue?.code, UbaaErrorCode.businessRejected);
    await expectLater(
      session.current.libraryLoanRenew(target),
      throwsA(
        isA<BackendException>().having((e) => e.issueId, '编号', isNotNull),
      ),
    );
    expect(attempts, 2);
    expect(diagnostics.records.last.code, UbaaErrorCode.outcomeUnknown);
    expect(
      diagnostics.records.last.writeOperation,
      WriteOperation.libraryLoanRenew,
    );
    expect(diagnostics.exportText(), isNot(contains('PRIVATE')));
  });

  test('专用服务错误和逐项失败都保留操作，取消或换号后不串号', () async {
    await session.bootstrap(triggerStartupRevalidation: false);
    final print = session.current.cloudPrint!;
    expect(session.current.cloudPrint, same(print));
    final results = await print.delete(['PRIVATE', 'PRIVATE'], scans: false);
    expect(results.first, isNull);
    expect(results.last?.issueId, isNotNull);
    expect(diagnostics.records.single.fileIndex, 2);
    await expectLater(
      session.current.classroom!.catalog('PRIVATE'),
      throwsA(isA<UiError>().having((e) => e.issueId, '编号', isNotNull)),
    );
    expect(
      diagnostics.records.last.operation,
      DiagnosticOperation.classroomCatalog,
    );
    expect(diagnostics.exportText(), isNot(contains('PRIVATE')));
    await session.logout();
    await expectLater(print.stations(), throwsA(anything));
    expect(diagnostics.recent, hasLength(2));
    expect(diagnostics.issue(results.last!.issueId!), isNotNull);
    diagnostics.bindAccount('other');
    expect(diagnostics.recent, isEmpty);
  });
}

class _Client extends FakeBridgeSessionClient {
  @override
  final cloudPrint = _Print();
  @override
  Future<BridgeCacheUsage> cacheUsage() async => throw const BackendException(
    UbaaErrorCode.timeout,
    cacheFailure: CacheError.busy,
    detail: 'PRIVATE',
  );
}

class _Print implements CloudPrintService {
  @override
  bool get isCurrent => true;
  @override
  Future<List<UiError?>> delete(
    List<String> ids, {
    required bool scans,
  }) async => [null, mapCoreError(code: UbaaErrorCode.timeout)];
  @override
  Future<List<PrintStation>> stations() async => throw StateError('PRIVATE');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
