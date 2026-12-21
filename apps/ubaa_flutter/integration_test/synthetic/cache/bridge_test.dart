import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

import '../../support/rust_library.dart';
import 'agenda_delivery_probe.dart';
import 'agenda_probe.dart';
import 'agenda_repeat_probe.dart';
import 'agenda_write_probe.dart';

const _accountId = '0123456789abcdef0123456789abcdef';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('原生 Bridge 客户端与统一账号仓储契约跨句柄生效', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('本地缓存合成验证'))),
    );
    await initializeRustLibrary();
    final directory = await Directory.systemTemp.createTemp(
      'ubaa-cache-probe-',
    );
    final key = Uint8List.fromList(List.filled(32, 7));
    BridgeClient? unauthClient;
    BridgeClient? accountClient;
    try {
      await probeAgenda(directory.path);
      await probeAgendaDelivery(tester, directory.path);
      await probeAgendaRepeat(tester, directory.path);
      await probeAgendaWriteFence(directory.path);

      unauthClient = await BridgeClient.open(configDir: directory.path);
      await _checkUnauthenticatedClient(unauthClient);

      await expectLater(
        () => BridgeClient.openAccount(
          configDir: directory.path,
          accountId: _accountId,
          expectedIdentity: 'synthetic',
          cacheKey: Uint8List(1),
        ),
        throwsA(isA<BridgeInitializationError>()),
      );

      accountClient = BridgeClient.openAccount(
        configDir: directory.path,
        accountId: _accountId,
        expectedIdentity: 'synthetic',
        cacheKey: key,
      ).client;
      await _checkEmptyAccountCache(accountClient);
      await _checkUnauthenticatedAccountReads(accountClient);
      await _checkLibbookCache(accountClient);
      await accountClient.clearCache();
      final usage = await accountClient.cacheUsage();
      expect(usage.entryCount.toInt(), 0);
      expect(usage.softLimitBytes.toInt(), 50 * 1024 * 1024);

      await _checkGradeBaseline(accountClient, directory.path, key);
      await accountClient.dispose();
      accountClient = null;

      await File('${directory.path}/business-cache/$_accountId.sqlite')
          .writeAsString('synthetic-corrupt');
      await expectLater(
        () => BridgeClient.openAccount(
          configDir: directory.path,
          accountId: _accountId,
          expectedIdentity: 'synthetic',
          cacheKey: key,
        ),
        throwsA(isA<BridgeInitializationError>()),
      );

      final liveClient = await const LiveBridgeAdapter().open(
        configDir: directory.path,
      );
      await liveClient.dispose();
      await expectLater(
        liveClient.resetNetworkRouting(),
        throwsA(
          isA<BackendException>()
              .having((error) => error.clientDisposed, '原生失效分类', isTrue)
              .having((error) => error.cacheFailure, '客户端失效不是缓存故障', isNull),
        ),
      );
    } finally {
      key.fillRange(0, key.length, 0);
      await unauthClient?.dispose();
      await accountClient?.dispose();
      await directory.delete(recursive: true);
    }
  });
}

Future<void> _checkUnauthenticatedClient(BridgeClient client) async {
  expect(client.rawDiagnosticsEnabled(), isFalse);
  final raw = jsonDecode(await client.exportRawDiagnostics()) as Map;
  expect(raw['enabled'], false);
  expect(raw['records'], isEmpty);
  client.setRawDiagnosticsEnabled(enabled: true);
  expect(client.rawDiagnosticsEnabled(), isTrue);
  final enabledRaw = jsonDecode(await client.exportRawDiagnostics()) as Map;
  expect(enabledRaw['enabled'], true);
  client.setRawDiagnosticsEnabled(enabled: false);
  expect(client.rawDiagnosticsEnabled(), isFalse);
  client.onNetworkChanged(online: false);
  client.onNetworkChanged(online: true);
  await expectLater(
    client.cloudPrintDocuments(scans: false),
    throwsA(
      isA<BridgeError>().having(
        (error) => error.code,
        '缺少会话',
        BridgeErrorCode.authenticationRequired,
      ),
    ),
  );
  await expectLater(
    client.cloudPrintScanPdf(ids: const []),
    throwsA(
      isA<BridgeError>()
          .having((error) => error.code, '本地参数无效', BridgeErrorCode.invalidInput)
          .having((error) => error.resolvedRoute, '选路前错误没有路线', isNull),
    ),
  );
  final cloud = await client.bhpanCapabilities();
  expect(cloud.directMetadata, BridgeBhpanCapability.available);
  expect(cloud.objectTransfer, BridgeBhpanCapability.available);
  expect(cloud.conditionalReplace, BridgeBhpanCapability.unverified);
  final transfer = BridgeBhpanTransfer();
  expect(transfer.progress().phase, BridgeBhpanTransferPhase.queued);
  transfer.cancel();
  expect(transfer.progress().phase, BridgeBhpanTransferPhase.cancelled);
  await expectLater(
    client.bhpanUpload(
      parent: 'unused',
      path: 'unused',
      name: 'notes.txt',
      transfer: transfer,
    ),
    throwsA(isA<BridgeError>()),
  );
  await expectLater(
    client.bhpanDownload(
      handles: ['unused'],
      name: 'notes',
      path: 'unused',
      overwrite: false,
      transfer: transfer,
    ),
    throwsA(isA<BridgeError>()),
  );
  await expectLater(
    client.bhpanRead(
      query: const BridgeBhpanQuery(view: BridgeBhpanReadView.personalRoot),
    ),
    throwsA(
      isA<BridgeError>().having(
        (error) => error.code,
        '云盘缺会话在网络前拒绝',
        BridgeErrorCode.authenticationRequired,
      ),
    ),
  );
  await expectLater(
    client.scanJudge(includeExpired: false, forceRefresh: false),
    throwsA(
      isA<BridgeError>().having(
        (error) => error.code,
        '希冀扫描缺会话',
        BridgeErrorCode.authenticationRequired,
      ),
    ),
  );
  await expectLater(
    client.scanSpoc(),
    throwsA(
      isA<BridgeError>().having(
        (error) => error.code,
        'SPOC 扫描缺会话',
        BridgeErrorCode.authenticationRequired,
      ),
    ),
  );
  await expectLater(
    client.scanEvaluation(),
    throwsA(
      isA<BridgeError>().having(
        (error) => error.code,
        '评教扫描缺会话',
        BridgeErrorCode.authenticationRequired,
      ),
    ),
  );
  await expectLater(
    client.scanScheduleImport(term: 'synthetic-term'),
    throwsA(
      isA<BridgeError>().having(
        (error) => error.code,
        '课表导入扫描缺会话',
        BridgeErrorCode.authenticationRequired,
      ),
    ),
  );
}

Future<void> _checkEmptyAccountCache(BridgeClient client) async {
  final local = LiveBridgeSessionClient(client, configDir: '');
  const courses = BykcCoursesKey(page: 1, size: 20, all: true);
  const defaultRecords = YgdkRecordsKey();
  const classifiedRecords = YgdkRecordsKey(classifyId: 1);
  expect(courses.backing, ResourceBacking.memoryOnly);
  expect(await local.readLocalDynamicSlot(courses), isNull);
  expect(await client.readBykcChosenCached(), isNull);
  expect(await local.readLocalDynamicSlot(defaultRecords), isNull);
  expect(await local.readLocalDynamicSlot(classifiedRecords), isNull);
  expect(await client.readProfileCached(), isNull);
  expect(await client.readEvaluationCached(), isNull);
  const day = CgyyDayKey(siteId: 4, date: '2026-09-22');
  expect(day.backing, ResourceBacking.memoryOnly);
  expect(await local.readLocalDynamicSlot(day), isNull);
  expect(await client.readCgyyDetailCached(orderId: 9), isNull);
  expect(await client.readCgyyOrdersCached(page: 0, size: 20), isNull);
  expect(await client.readTodayCached(), isNull);
  expect(await client.readJudgeCached(includeExpired: false), isNull);
  expect(
    await client.readJudgeDetailCached(
      key: const BridgeJudgeAssignmentKey(courseId: '12', assignmentId: '101'),
    ),
    isNull,
  );
  expect(await client.readAcademicTermsCached(), isNull);
  expect(await client.readAcademicWeeksCached(term: '2025-2026-1'), isNull);
  expect(
    await client.readAcademicWeekCached(term: '2025-2026-1', week: 3),
    isNull,
  );
  expect(await client.readAcademicExamsCached(term: '2025-2026-1'), isNull);
  expect(await client.readAcademicGradesCached(term: '2025-2026-1'), isNull);
  expect(await client.readHomeSigninCached(), isNull);
  expect(await client.readHomeSpocCached(), isNull);
  expect(
    await client.readHomeSpocDetailCached(assignmentId: 'synthetic'),
    isNull,
  );
  expect(await client.readHomeYgdkCached(), isNull);
}

Future<void> _checkUnauthenticatedAccountReads(BridgeClient client) async {
  for (final call in <Future<dynamic> Function()>[
    () => client.bykcCourseCatalog(page: 1, size: 20, all: true),
    () => client.ygdkRecords(page: 1, size: 20, classifyId: null),
    client.userInfo,
    () => client.cgyyOrders(page: 0, size: 20),
    client.signinToday,
    () => client.grades(term: '2025-2026-1'),
  ]) {
    await expectLater(
      call(),
      throwsA(
        isA<BridgeError>().having(
          (error) => error.code,
          '缺少会话',
          BridgeErrorCode.authenticationRequired,
        ),
      ),
    );
  }
}

Future<void> _checkGradeBaseline(
  BridgeClient client,
  String directory,
  Uint8List key,
) async {
  const term = '2026-2027-1';
  const value = BridgeGradeScoreBaseline(
    termCode: term,
    termName: '合成学期',
    scores: [
      BridgeGradeScoreEntry(
        key: 'code:synthetic',
        courseName: '合成成绩课程',
        score: '89',
      ),
    ],
  );
  expect(await client.updateGradeScoreBaseline(latest: value), isNull);
  final reopened = BridgeClient.openAccount(
    configDir: directory,
    accountId: _accountId,
    expectedIdentity: 'synthetic',
    cacheKey: key,
  ).client;
  try {
    final saved = await reopened.readGradeScoreBaseline(term: term);
    expect(saved!.scores.single.score, '89');
    expect(saved.scores.single.courseName, '合成成绩课程');
    expect(await reopened.readGradeScoreBaseline(term: '2026-2027-2'), isNull);
  } finally {
    await reopened.dispose();
  }
}

Future<void> _checkLibbookCache(BridgeClient client) async {
  final local = LiveBridgeSessionClient(client, configDir: '');
  const seats = LibbookSeatsKey(
    areaId: 'a1',
    day: '2026-09-22',
    segment: '合成时段',
    startTime: '08:00',
    endTime: '09:00',
  );
  const bookings = LibbookBookingsKey();
  expect(seats.backing, ResourceBacking.memoryOnly);
  expect(bookings.backing, ResourceBacking.memoryOnly);
  expect(await local.readLocalDynamicSlot(seats), isNull);
  expect(await local.readLocalDynamicSlot(bookings), isNull);
  await expectLater(
    client.libbookBookings(page: 1, limit: 20),
    throwsA(
      isA<BridgeError>().having(
        (error) => error.code,
        '合成配置缺少会话',
        BridgeErrorCode.authenticationRequired,
      ),
    ),
  );
}
