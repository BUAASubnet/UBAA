import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';

void main() {
  test('同一后台操作的不同原因不合并，重复刷新不挤掉用户操作', () {
    final log = LocalDiagnostics();
    for (final status in [
      PlatformPermissionStatus.denied,
      PlatformPermissionStatus.restricted,
    ]) {
      log.record(
        operation: DiagnosticOperation.signinSave,
        error: mapCoreError(code: UbaaErrorCode.permissionDenied),
        cause: PlatformCapabilityException(PlatformPermission.photoAdd, status),
        background: true,
      );
    }
    expect(log.recent, hasLength(2));
    for (var i = 0; i < 101; i++) {
      log.record(
        operation: DiagnosticOperation.read,
        error: mapCoreError(code: UbaaErrorCode.timeout),
        feature: FeatureId.signin,
        background: true,
      );
    }
    expect(log.recent, hasLength(3));
    expect(log.recent.first.count, 101);
  });
  test('重启后仍执行七天、100 条和 256 KiB 限制，清空不保留旧摘要', () async {
    final store = MemoryPreferenceValues();
    final log = LocalDiagnostics(storage: store);
    final longFrame = 'package:ubaa_app/src/ui/${'a' * 360}';
    for (var i = 0; i < 100; i++) {
      log.record(
        operation: DiagnosticOperation.read,
        error: mapCoreError(code: UbaaErrorCode.timeout),
        stackTrace: StackTrace.fromString(
          [
            for (var frame = 0; frame < 8; frame++) '$longFrame$frame.dart:1:1',
          ].join('\n'),
        ),
      );
    }
    await log.flushed;
    final json = (await store.read('ubaa.diagnostics.v3'))!;
    expect(utf8.encode(json).length, lessThanOrEqualTo(256 * 1024));
    final rows = jsonDecode(json) as List;
    expect(rows.length, lessThan(100));
    rows.first['time'] = DateTime.now()
        .subtract(const Duration(days: 8))
        .toIso8601String();
    await store.write('ubaa.diagnostics.v3', jsonEncode(rows));
    final restored = LocalDiagnostics(storage: store);
    await restored.flushed;
    expect(restored.recent.length, rows.length - 1);
    restored.clear();
    await restored.flushed;
    final clean = LocalDiagnostics(storage: store);
    await clean.flushed;
    expect(clean.recent, isEmpty);
  });

  test('读回失败沿用读错误编号，关联原写入，不混入相邻查询', () async {
    final storage = MemoryPreferenceValues();
    final log = LocalDiagnostics(storage: storage);
    final commit = log.record(
      operation: DiagnosticOperation.writeCommit,
      error: mapCoreError(code: UbaaErrorCode.outcomeUnknown),
      writeOperation: WriteOperation.spocSubmitAssignment,
    );
    final other = log.record(
      operation: DiagnosticOperation.read,
      error: mapCoreError(code: UbaaErrorCode.parseError),
      feature: FeatureId.grades,
    );
    final read = log.record(
      operation: DiagnosticOperation.read,
      error: mapCoreError(code: UbaaErrorCode.timeout),
      feature: FeatureId.spoc,
    );
    log.markReadback(WriteOperation.spocSubmitAssignment, read, commit);
    await log.flushed;
    final restored = LocalDiagnostics(storage: storage);
    await restored.flushed;
    expect(restored.recent, hasLength(2));
    expect(restored.recent.first.code, UbaaErrorCode.outcomeUnknown);
    final report = restored.exportText(issueId: commit.issueId);
    expect(report, isNot(contains(other.issueId!)));
    final rows = jsonDecode(report)['events'] as List;
    expect(rows, hasLength(2));
    expect(rows.last['operation'], 'readback');
    expect(rows.last['issue_id'], read.issueId);
    expect(rows.last['related_issue_id'], commit.issueId);
  });
  test('旧版无归属记录不分配给账号，启动记录与登录前记录分开', () async {
    final storage = MemoryPreferenceValues();
    await storage.write(
      'ubaa.diagnostics.v3',
      jsonEncode([
        {
          'time': DateTime.now().toIso8601String(),
          'code': 'timeout',
          'operation': 'read',
          'issue_id': 'UBAA-old',
        },
      ]),
    );
    final log = LocalDiagnostics(storage: storage);
    await log.flushed;
    final startup = log.record(
      operation: DiagnosticOperation.initialization,
      error: mapCoreError(code: UbaaErrorCode.internalError),
    );
    final login = log.record(
      operation: DiagnosticOperation.login,
      error: mapCoreError(code: UbaaErrorCode.timeout),
    );
    log.bindAccount('local');
    expect(log.exportText(), isNot(contains('UBAA-old')));
    expect(log.exportText(), isNot(contains(login.issueId!)));
    expect(log.recent.single.issueId, startup.issueId);
  });

  test('后台连续同因失败合并，换号和重启隔离，清空后不再可导出', () async {
    final storage = MemoryPreferenceValues();
    final log = LocalDiagnostics(storage: storage);
    log.bindAccount('PRIVATE-A', persistedTag: 'local-a');
    await log.flushed;
    UiError fail() => log.record(
      operation: DiagnosticOperation.read,
      feature: FeatureId.signin,
      error: mapCoreError(code: UbaaErrorCode.timeout),
      background: true,
    );
    final id = fail().issueId;
    expect(fail().issueId, id);
    expect(log.recent.single.count, 2);
    log.bindAccount('PRIVATE-B');
    expect(log.recent, isEmpty);
    fail();
    await log.flushed;
    expect(log.exportText(issueId: id), isNot(contains(id!)));
    final restored = LocalDiagnostics(storage: storage)
      ..bindAccount('PRIVATE-A', persistedTag: 'local-a');
    await restored.flushed;
    expect(restored.recent.single.issueId, id);
    expect(restored.recent.single.count, 2);
    expect(restored.exportText(), isNot(contains('PRIVATE')));
    restored.clear();
    expect(restored.recent, isEmpty);
    await restored.flushed;
    expect(restored.exportText(), isNot(contains(id)));
  });

  test('历史与本次共享容量上限，已有编号不重复记录，关联链只列一项', () async {
    final storage = MemoryPreferenceValues();
    final log = LocalDiagnostics(storage: storage, capacity: 2);
    final first = log.record(
      operation: DiagnosticOperation.read,
      error: mapCoreError(code: UbaaErrorCode.timeout),
    );
    await log.flushed;
    final restored = LocalDiagnostics(storage: storage, capacity: 2);
    await restored.flushed;
    final second = restored.record(
      operation: DiagnosticOperation.read,
      error: mapCoreError(code: UbaaErrorCode.authenticationRequired),
    );
    final third = restored.record(
      operation: DiagnosticOperation.login,
      error: mapCoreError(code: UbaaErrorCode.networkError),
      relatedIssueId: second.issueId,
    );
    expect(
      restored
          .record(operation: DiagnosticOperation.read, error: third)
          .issueId,
      third.issueId,
    );
    expect(restored.exportText(), isNot(contains(first.issueId!)));
    expect(restored.recent.single.issueId, third.issueId);
    expect(
      jsonDecode(restored.exportText(issueId: third.issueId))['events'],
      hasLength(2),
    );
  });

  test('开始新登录清除已退出账号作用域后不再暴露上一账号记录', () async {
    final log = LocalDiagnostics();
    log.bindAccount('PRIVATE-A');
    final issueA = log.record(
      operation: DiagnosticOperation.read,
      feature: FeatureId.signin,
      error: mapCoreError(code: UbaaErrorCode.timeout),
    );
    log.bindAccount(null);
    expect(log.recent.map((r) => r.issueId), [issueA.issueId]);

    log.clearExitedAccountScope();
    expect(log.recent, isEmpty);
    expect(log.records, isEmpty);
    expect(log.exportText(), isNot(contains(issueA.issueId!)));

    log.bindAccount('PRIVATE-A');
    expect(log.recent.map((r) => r.issueId), [issueA.issueId]);
  });
}
