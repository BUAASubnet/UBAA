import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

LocalDiagnostics newStartupDiagnostics(PreferenceValues preferences) =>
    LocalDiagnostics(storage: preferences)
      ..setEnvironment(platform: Platform.operatingSystem);

Future<String> attachHttpDiagnostics(
  String summary,
  AppSession? session,
) async {
  final client = session?.activeClient;
  if (session == null || client == null) return summary;
  final generation = session.accountGeneration;
  try {
    final local = jsonDecode(summary);
    final http = jsonDecode(await session.exportRawDiagnostics());
    if (session.isDisposed ||
        !identical(client, session.activeClient) ||
        generation != session.accountGeneration ||
        local is! Map<String, dynamic> ||
        local['schema_version'] != 3 ||
        http is! Map<String, dynamic> ||
        http['records'] is! List) {
      return summary;
    }
    return const JsonEncoder.withIndent('  ').convert({
      ...local,
      'schema_version': 5,
      'report_type': 'full_diagnostics',
      'contains_sensitive_data': true,
      'raw_http': http,
    });
  } on Object {
    return summary;
  }
}

void showMaterialRecoveryNotice(
  GlobalKey<ScaffoldMessengerState> messenger,
  AppSession session,
  UiError notice,
) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!session.isDisposed && session.phase.value == AppPhase.login) {
      messenger.currentState?.showSnackBar(
        SnackBar(content: Text(notice.message)),
      );
    }
  });
}

Future<void> readDiagnosticVersion(
  LocalDiagnostics diagnostics,
  PlatformAppInformation information, {
  bool Function()? isCurrent,
}) async {
  try {
    final version = await information.version();
    if (isCurrent?.call() ?? true) {
      diagnostics.setEnvironment(appVersion: version);
    }
  } on Object {
    // 版本不可用不影响启动、排障或导出。
  }
}

UiError recordStartupError(
  LocalDiagnostics diagnostics,
  DiagnosticInitializationStage stage,
  Object error,
  StackTrace stackTrace,
) {
  final safe =
      error is InitializationException || error is SecureMaterialException
      ? error
      : const InitializationException(
          InitializationFailure.componentUnavailable,
        );
  return diagnostics.record(
    operation: DiagnosticOperation.initialization,
    initializationStage: stage,
    error: const UiErrorMapper().fromException(safe),
    cause: error,
    stackTrace: stackTrace,
  );
}

Widget startupApplication({
  required Widget home,
  ThemeMode themeMode = ThemeMode.system,
  UbaaAccent accent = UbaaAccent.blue,
  DiagnosticReportExporter reportExporter = const DiagnosticReportExporter(),
  Future<bool> Function(AppLink)? openLink,
}) => MaterialApp(
  title: 'UBAA',
  locale: UbaaTheme.locale,
  supportedLocales: UbaaTheme.supportedLocales,
  localizationsDelegates: UbaaTheme.localizationsDelegates,
  debugShowCheckedModeBanner: false,
  theme: UbaaTheme.light(accent: accent),
  darkTheme: UbaaTheme.dark(accent: accent),
  themeMode: themeMode,
  builder: (context, child) => UiDiagnosticsScope(
    exportReport: reportExporter.export,
    exportLabel: reportExporter.supportsSharing ? '分享诊断报告' : '保存诊断报告',
    openAppLink: openLink,
    child: child!,
  ),
  home: home,
);

/// 启动页使用首帧前读出的主题，与宿主保持一致；不加载完整本地化与诊断包装。
class UbaaBootSplash extends StatelessWidget {
  const UbaaBootSplash({
    super.key,
    this.themeMode = ThemeMode.system,
    this.accent = UbaaAccent.blue,
  });
  final ThemeMode themeMode;
  final UbaaAccent accent;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'UBAA',
    debugShowCheckedModeBanner: false,
    theme: UbaaTheme.light(accent: accent),
    darkTheme: UbaaTheme.dark(accent: accent),
    themeMode: themeMode,
    home: const UbaaSplashView(),
  );
}

class StartupFailure extends StatelessWidget {
  const StartupFailure({
    super.key,
    required this.error,
    this.onRetry,
    required this.stage,
    required this.diagnostics,
    this.retryLabel = '重新打开',
    this.showRestartHint = true,
  });
  final UiError error;
  final VoidCallback? onRetry;
  final DiagnosticInitializationStage stage;
  final LocalDiagnostics diagnostics;
  final String retryLabel;
  final bool showRestartHint;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(error.title),
              const SizedBox(height: 12),
              Text(error.message),
              const SizedBox(height: 12),
              Text(
                '失败阶段：${switch (stage) {
                  DiagnosticInitializationStage.sdk => 'SDK 初始化',
                  DiagnosticInitializationStage.bridgeCheck => 'Bridge 自检',
                  DiagnosticInitializationStage.platformCapabilities => '平台能力初始化',
                  DiagnosticInitializationStage.backendOpen => '打开后端',
                  DiagnosticInitializationStage.backendInstall => '装配应用',
                  DiagnosticInitializationStage.localAccountRestore => '恢复本机账号',
                  DiagnosticInitializationStage.sessionState => '检查会话状态',
                  DiagnosticInitializationStage.credentialRestore => '读取记住的登录资料',
                }}',
              ),
              SelectableText('诊断编号：${error.issueId}'),
              const SizedBox(height: 12),
              if (onRetry != null)
                FilledButton(onPressed: onRetry, child: Text(retryLabel))
              else if (showRestartHint)
                const Text('请关闭应用后重新打开。'),
              TextButton.icon(
                onPressed: () =>
                    uiShowDiagnosticsDialog(context, diagnostics.exportText),
                icon: const Icon(Icons.bug_report_outlined),
                label: const Text('诊断信息'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
