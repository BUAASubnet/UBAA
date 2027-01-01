import 'package:flutter/foundation.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart'
    show LocalDiagnostics, DiagnosticOperation;

import '../bridge/bridge_adapter.dart';
import 'session_services.dart';
import '../store/resource_store.dart';

/// 当前账号直接读取以及派生的本地成绩基线。
mixin AppSessionReads {
  Future<T> trackWrite<T>(Future<T> action);
  @protected
  BridgeSessionClient requireActiveWriteClient();

  BridgeSessionClient get client;

  @protected
  Future<T> runService<T>(
    DiagnosticOperation operation,
    Future<T> Function(BridgeSessionClient client) call, {
    bool cacheOnly = false,
  }) {
    final client = requireActiveWriteClient();
    return services.run(operation, () => call(client), cacheOnly: cacheOnly);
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
    StudentKind? degree,
  }) => runService(
    DiagnosticOperation.gradeWatch,
    (client) => trackWrite(
      client.updateGradeScoreBaseline(latest: latest, degree: degree),
    ),
  );

  Future<CampusAccountSnapshot> readCachedCampusAccount() => runService(
    DiagnosticOperation.portalMetrics,
    (client) => client.readCachedCampusAccount(),
    cacheOnly: true,
  );

  Future<ReadResult<FinanceIncomes>?> readCachedFinance() => runService(
    DiagnosticOperation.financeCache,
    (client) => client.readCachedFinance(),
    cacheOnly: true,
  );

  Future<ReadResult<FinanceIncomes>> fetchFinanceIncomes() => runService(
    DiagnosticOperation.financeRefresh,
    (client) => client.fetchFinanceIncomes(),
  );

  Future<ReadResult<FinancePrivateReimbursements>?>
  readCachedFinancePrivateReimbursements() => runService(
    DiagnosticOperation.financeCache,
    (client) => client.readCachedFinancePrivateReimbursements(),
    cacheOnly: true,
  );

  Future<ReadResult<FinancePrivateReimbursements>>
  fetchFinancePrivateReimbursements() => runService(
    DiagnosticOperation.financeRefresh,
    (client) => client.fetchFinancePrivateReimbursements(),
  );

  Future<ReadResult<HealthCloudPage>> fetchHealthCloudPage({String? year}) =>
      runService(
        DiagnosticOperation.healthCloudRead,
        (client) => client.fetchHealthCloudPage(year: year),
      );

  Future<ReadResult<DormitorySnapshot>> fetchDormitorySnapshot() => runService(
    DiagnosticOperation.dormitoryRead,
    (client) => client.fetchDormitorySnapshot(),
  );

  ResourceStore get store;
  LocalDiagnostics get diagnostics;
  bool get isActive;
  void reportSchoolError(UiError issue);
  late final services = SessionServices(
    client,
    diagnostics,
    () => isActive,
    reportSchoolError,
    trackWrite,
    store.telemetry,
  );

  ClassroomService? get classroom => services.classroom;
  SpocFilesService? get spocFiles => services.files;
  IhomeService? get ihome => services.ihome;
  MailService? get mail => services.mail;
  RepairService? get repair => services.repair;
  BhpanService? get bhpan => services.bhpan;
  CloudPrintService? get cloudPrint => services.cloudPrint;
  AgendaBackend? get agendaBackend => client.agendaBackend;
}
