import 'package:flutter/foundation.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/bridge_adapter.dart';

/// 当前账号直接读取以及派生的本地成绩基线。
mixin AppSessionReads {
  @protected
  BridgeSessionClient requireActiveWriteClient();

  BridgeSessionClient? get activeClient;
  AgendaBackend? get activeAgendaBackend;

  Future<List<String>> readJudgeOverrides({required String term}) =>
      requireActiveWriteClient().readJudgeOverrides(term: term);

  Future<GradeScoreBaseline?> readGradeScoreBaseline({
    required String term,
    StudentKind? degree,
  }) => requireActiveWriteClient().readGradeScoreBaseline(
    term: term,
    degree: degree,
  );

  Future<GradeScoreBaseline?> updateGradeScoreBaseline({
    required GradeScoreBaseline latest,
    GradeScoreBaseline? legacy,
    StudentKind? degree,
  }) => requireActiveWriteClient().updateGradeScoreBaseline(
    latest: latest,
    legacy: legacy,
    degree: degree,
  );

  Future<CampusAccountSnapshot> readCachedCampusAccount() =>
      requireActiveWriteClient().readCachedCampusAccount();

  Future<PortalIdentity> fetchPortalIdentity() =>
      requireActiveWriteClient().fetchPortalIdentity();

  Future<NetworkUsage> fetchNetworkUsage() =>
      requireActiveWriteClient().fetchNetworkUsage();

  Future<FinanceSnapshot?> readCachedFinance() =>
      requireActiveWriteClient().readCachedFinance();

  Future<FinanceSnapshot> fetchFinanceIncomes() =>
      requireActiveWriteClient().fetchFinanceIncomes();

  Future<HealthCloudPage> fetchHealthCloudPage({String? year}) =>
      requireActiveWriteClient().fetchHealthCloudPage(year: year);

  Future<DormitorySnapshot> fetchDormitorySnapshot() =>
      requireActiveWriteClient().fetchDormitorySnapshot();

  IhomeService? get ihome => activeClient?.ihome;
  BhpanService? get bhpan => activeClient?.bhpan;
  CloudPrintService? get cloudPrint => activeClient?.cloudPrint;
  AgendaBackend? get agendaBackend => activeAgendaBackend;
}
