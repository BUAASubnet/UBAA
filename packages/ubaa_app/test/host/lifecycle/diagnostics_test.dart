import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/host.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' show widgetAccounts;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/src/ui/app/profile.dart';
import '../support/host/fakes.dart' show fixtureCapabilities;
import '../support/host_harness.dart';

void main() {
  testWidgets('从首页真实读取失败进入最近问题，单次分享不读取 HTTP', (tester) async {
    const channel = MethodChannel('cn.edu.buaa.ubaa/agenda-file');
    Map? shared;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'shareReport') shared = call.arguments as Map;
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
    );
    final diagnostics = LocalDiagnostics();
    final client = _DiagnosticsClient()
      ..onFetchCoreSlot = (id, _, _) async {
        if (id == CoreSlotId.signinToday) {
          throw const BackendException(
            UbaaErrorCode.timeout,
            resolvedRoute: ConnectionMode.webVpn,
            detail: 'PRIVATE',
          );
        }
        return null;
      };
    final backend = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
        startupDiagnostics: diagnostics,
        materialRecovery: MaterialTransactionRecovery.reconciled,
        diagnosticReportExporter: const DiagnosticReportExporter(
          operatingSystem: 'android',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('诊断信息'),
      250,
      scrollable: find.descendant(
        of: find.byType(ProfileView),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('诊断信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('诊断信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('最近的问题'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('每日课程').last);
    await tester.pumpAndSettle();
    expect(find.text('这通常是学校系统或网络波动导致'), findsOneWidget);
    await tester.tap(find.text('官网正常？查看技术信息与反馈'));
    await tester.pumpAndSettle();
    expect(find.text('复制编号'), findsOneWidget);
    await tester.tap(find.text('分享本次问题'));
    await _waitForShare(tester, () => shared);
    await tester.pumpAndSettle();
    final text = utf8.decode((shared!['bytes'] as List).cast<int>());
    final report = jsonDecode(text) as Map;
    expect(report['schema_version'], 3);
    expect((report['events'] as List).single['feature'], 'signin');
    expect(report.containsKey('raw_http'), isFalse);
    expect(text, isNot(contains('PRIVATE')));
    expect(client.exports, 0);
  });

  testWidgets('设置分享完整诊断保留来自 Bridge 的原始脱敏报告', (tester) async {
    const channel = MethodChannel('cn.edu.buaa.ubaa/agenda-file');
    Map? shared;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'shareReport') shared = call.arguments as Map;
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
    );
    final diagnostics = LocalDiagnostics();
    final issue = diagnostics.record(
      operation: DiagnosticOperation.initialization,
      error: const UiError(
        code: UbaaErrorCode.internalError,
        title: '测试',
        message: '合成错误',
      ),
    );
    final backend = FakeBridgeAdapter(
      accountClientFactory: (_, _) => _DiagnosticsClient(),
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
        startupDiagnostics: diagnostics,
        materialRecovery: MaterialTransactionRecovery.reconciled,
        diagnosticReportExporter: const DiagnosticReportExporter(
          operatingSystem: 'android',
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('诊断信息'),
      250,
      scrollable: find.descendant(
        of: find.byType(ProfileView),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('诊断信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('诊断信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享完整诊断'));
    await tester.pumpAndSettle();
    expect(shared, isNull);
    expect(find.textContaining('1 条请求'), findsOneWidget);
    await tester.tap(find.text('确认分享'));
    await _waitForShare(tester, () => shared);
    await tester.pumpAndSettle();
    final report =
        jsonDecode(utf8.decode((shared!['bytes'] as List).cast<int>())) as Map;
    expect(report['schema_version'], 5);
    expect(report['report_type'], 'full_diagnostics');
    final events = (report['events'] as List).cast<Map>();
    expect(events.map((event) => event['issue_id']), contains(issue.issueId));
    expect(
      events.map((event) => event['local_reason']),
      contains('material_transaction_reconciled'),
    );
    expect(report['raw_http'], {
      'redacted': true,
      'records': [
        {'sequence': 1},
      ],
    });
  });

  testWidgets('后端创建失败可分享对应报告，保留阶段、原始原因与构建版本', (tester) async {
    const channel = MethodChannel('cn.edu.buaa.ubaa/agenda-file');
    Map? shared;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'shareReport') shared = call.arguments as Map;
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final appInformation = _PendingAppInformation();
    await tester.pumpWidget(
      buildTestHost(
        appInformation: appInformation,
        diagnosticReportExporter: const DiagnosticReportExporter(
          operatingSystem: 'android',
        ),
        backendFactory: () => throw TimeoutException('模拟超时'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('诊断信息'));
    await tester.pumpAndSettle();
    appInformation.completeVersion('2.0.1+2100');
    await tester.pump();
    await tester.tap(find.text('分享诊断报告'));
    await tester.pumpAndSettle();
    expect(shared, isNotNull);
    final report =
        jsonDecode(utf8.decode((shared!['bytes'] as List).cast<int>()))
            as Map<String, dynamic>;
    final event = (report['events'] as List).single as Map<String, dynamic>;
    expect(event['operation'], 'initialization');
    expect(event['cause'], 'timeout');
    expect(event['initialization_stage'], 'backendOpen');
    expect(report['platform'], Platform.operatingSystem);
    expect(report['app_version'], '2.0.1+2100');
    expect(shared!['name'], endsWith('.json'));
    expect(appInformation.opened, isEmpty);
    expect(find.text('请勿公开分享'), findsNothing);
    await tester.tap(find.text('打开反馈页面'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加入用户群'));
    await tester.pumpAndSettle();
    expect(appInformation.opened, [AppLink.feedback, AppLink.userGroup]);
  });

  testWidgets('诊断版本读取未完成时可关闭宿主且不遗留定时器', (tester) async {
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(),
        appInformation: _PendingAppInformation(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('SDK 启动失败在重启后仍可分享，保留旧版本与平台', (tester) async {
    const channel = MethodChannel('cn.edu.buaa.ubaa/agenda-file');
    Map? shared;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'shareReport') shared = call.arguments as Map;
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final preferences = MemoryPreferenceValues();
    final oldInformation = _PendingAppInformation()
      ..completeVersion('2.0.1+2100');
    final oldFailure = FormatException('模拟 SDK 故障');
    Widget? launched;
    await expectLater(
      bootstrapUbaaHost(
        ensureFlutterInitialized: () {},
        initializeSdk: () async => throw oldFailure,
        debugHello: () => 'UBAA FRB 2.13.0',
        createCapabilities: (_) async => fixtureCapabilities(),
        runApplication: (app) => launched = app,
        preferenceValues: preferences,
        appInformation: oldInformation,
      ),
      throwsA(same(oldFailure)),
    );
    await tester.pumpWidget(launched!);
    final issue = tester
        .widget<EditableText>(find.textContaining('诊断编号：UBAA-'))
        .controller
        .text
        .split('：')
        .last;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      buildTestHost(
        preferenceValues: preferences,
        appInformation: _PendingAppInformation()..completeVersion('2.0.2+2110'),
        diagnosticReportExporter: const DiagnosticReportExporter(
          operatingSystem: 'android',
        ),
        backendFactory: () => throw StateError('模拟后端故障'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('诊断信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享诊断报告'));
    await tester.pumpAndSettle();
    final report =
        jsonDecode(utf8.decode((shared!['bytes'] as List).cast<int>()))
            as Map<String, dynamic>;
    final previous = (report['previous_events'] as List).single as Map;
    expect(previous['issue_id'], issue);
    expect(previous['cause'], 'format');
    expect(previous['initialization_stage'], 'sdk');
    expect(previous['app_version'], '2.0.1+2100');
    expect(previous['platform'], Platform.operatingSystem);
    expect(report['app_version'], '2.0.2+2110');
  });

  testWidgets('个人页诊断信息不展示报告内容，分享的摘要不含账号资料', (tester) async {
    const channel = MethodChannel('cn.edu.buaa.ubaa/agenda-file');
    Map? shared;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'shareReport') shared = call.arguments as Map;
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final accounts = await widgetAccounts(tester);
    final backend = FakeBridgeAdapter(
      bootstrapByAccount: {
        'fixture-user': sampleBootstrapData(
          accountId: 'fixture-private-account',
          displayName: 'fixture-private-name',
        ),
      },
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
        diagnosticReportExporter: const DiagnosticReportExporter(
          operatingSystem: 'android',
        ),
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('诊断信息'),
      250,
      scrollable: find.descendant(
        of: find.byType(ProfileView),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('诊断信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('诊断信息'));
    await tester.pumpAndSettle();
    expect(find.textContaining('schema_version'), findsNothing);
    await tester.tap(find.text('分享完整诊断'));
    await tester.pumpAndSettle();
    expect(shared, isNull);
    expect(find.textContaining('仅含错误摘要'), findsOneWidget);
    await tester.tap(find.text('确认分享'));
    await _waitForShare(tester, () => shared);
    await tester.pumpAndSettle();
    final report = utf8.decode((shared!['bytes'] as List).cast<int>());
    expect(report, isNot(contains('fixture-private-name')));
    expect(report, isNot(contains('fixture-private-account')));
  });

  testWidgets('初始化失败时未登录用户也能在登录页分享本地排障报告', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const channel = MethodChannel('cn.edu.buaa.ubaa/agenda-file');
    Map? shared;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'shareReport') shared = call.arguments as Map;
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(openError: StateError('模拟原始个人数据')),
        diagnosticReportExporter: const DiagnosticReportExporter(
          operatingSystem: 'android',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('诊断信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享诊断报告'));
    await _waitForShare(tester, () => shared);
    await tester.pumpAndSettle();
    final report = utf8.decode((shared!['bytes'] as List).cast<int>());
    expect(report, contains('initialization'));
    expect(report, contains('internal_error'));
    expect(report, contains('UBAA-'));
    expect(report, isNot(contains('模拟原始个人数据')));
    expect(tester.takeException(), isNull);
  });
}

Future<void> _waitForShare(WidgetTester tester, Map? Function() read) async {
  await tester.pump();
  await tester.runAsync(() async {
    for (var i = 0; i < 100 && read() == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
}

class _DiagnosticsClient extends FakeBridgeSessionClient {
  int exports = 0;
  @override
  Future<String> exportRawDiagnostics() async {
    exports++;
    return '{"redacted":true,"records":[{"sequence":1}]}';
  }
}

class _PendingAppInformation implements PlatformAppInformation {
  final _version = Completer<String?>();
  final opened = <AppLink>[];

  void completeVersion(String version) => _version.complete(version);

  @override
  Future<String?> version() => _version.future;

  @override
  Future<bool> open(AppLink link) async {
    opened.add(link);
    return true;
  }
}
