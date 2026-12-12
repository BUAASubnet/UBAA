import 'package:flutter/foundation.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart'
    show LocalDiagnostics, DiagnosticOperation;

import '../bridge/bridge_adapter.dart';
import 'session_services.dart';

/// 当前账号直接读取以及派生的本地成绩基线。
mixin AppSessionReads {
  @protected
  BridgeSessionClient requireActiveWriteClient();

  BridgeSessionClient? get activeClient;
  AgendaBackend? get activeAgendaBackend;

  @protected
  Future<T> runService<T>(
    DiagnosticOperation operation,
    Future<T> Function(BridgeSessionClient client) call,
  ) {
    final client = requireActiveWriteClient();
    return _currentServices!.run(operation, () => call(client));
  }

  Future<List<String>> readJudgeOverrides({required String term}) => runService(
    DiagnosticOperation.courseHub,
    (client) => client.readJudgeOverrides(term: term),
  );

  Future<GradeScoreBaseline?> readGradeScoreBaseline({
    required String term,
    StudentKind? degree,
  }) => runService(
    DiagnosticOperation.gradeWatch,
    (client) => client.readGradeScoreBaseline(term: term, degree: degree),
  );

  Future<GradeScoreBaseline?> updateGradeScoreBaseline({
    required GradeScoreBaseline latest,
    GradeScoreBaseline? legacy,
    StudentKind? degree,
  }) => runService(
    DiagnosticOperation.gradeWatch,
    (client) => client.updateGradeScoreBaseline(
      latest: latest,
      legacy: legacy,
      degree: degree,
    ),
  );

  Future<CampusAccountSnapshot> readCachedCampusAccount() => runService(
    DiagnosticOperation.portalMetrics,
    (client) => client.readCachedCampusAccount(),
  );

  Future<PortalIdentity> fetchPortalIdentity() => runService(
    DiagnosticOperation.portalIdentity,
    (client) => client.fetchPortalIdentity(),
  );

  Future<NetworkUsage> fetchNetworkUsage() => runService(
    DiagnosticOperation.networkUsage,
    (client) => client.fetchNetworkUsage(),
  );

  Future<FinanceSnapshot?> readCachedFinance() => runService(
    DiagnosticOperation.financeCache,
    (client) => client.readCachedFinance(),
  );

  Future<FinanceSnapshot> fetchFinanceIncomes() => runService(
    DiagnosticOperation.financeRefresh,
    (client) => client.fetchFinanceIncomes(),
  );

  Future<HealthCloudPage> fetchHealthCloudPage({String? year}) => runService(
    DiagnosticOperation.healthCloudRead,
    (client) => client.fetchHealthCloudPage(year: year),
  );

  LocalDiagnostics get diagnostics;
  int get accountGeneration;
  bool get isDisposed;
  void reportSchoolError(UiError issue);
  SessionServices? _services;
  SessionServices? get _currentServices {
    final client = activeClient;
    if (client == null || isDisposed) return null;
    final existing = _services;
    if (existing != null && existing.current()) return existing;
    final generation = accountGeneration;
    return _services = SessionServices(
      client,
      diagnostics,
      () =>
          !isDisposed &&
          accountGeneration == generation &&
          identical(activeClient, client),
      reportSchoolError,
    );
  }

  ClassroomService? get classroom => _currentServices?.classroom;
  SpocFilesService? get spocFiles => _currentServices?.files;
  IhomeService? get ihome => _currentServices?.ihome;
  BhpanService? get bhpan => _currentServices?.bhpan;
  CloudPrintService? get cloudPrint => _currentServices?.cloudPrint;
  AgendaBackend? get agendaBackend => activeAgendaBackend;
}
