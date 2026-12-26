import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../../store/resource_slot.dart';
import '../../features/bhpan/view.dart';
import '../../features/cloud_print/access.dart';
import '../../features/cloud_print/view.dart';
import '../../features/dormitory/view.dart';
import '../../features/finance/view.dart';
import '../../features/health_cloud/view.dart';
import '../../features/ihome/view.dart';
import '../../features/library_loans/view.dart';
import '../../features/repair/access.dart';
import '../../features/repair/view.dart';
import '../../write_callbacks.dart' show LibraryLoanRenewStarter;
import '../about.dart';
import '../app_service/update_controls.dart' show AppUpdateControls;

/// 主壳内可打开的工具与校园服务二级页类型。
enum ShellUtility {
  settings('设置'),
  dataPrivacy('数据与隐私'),
  about('关于'),
  bhpan('云盘', wireName: 'bhpan'),
  cloudPrint('图书馆云打印', wireName: 'cloud_print'),
  ihome('iHome', wireName: 'ihome'),
  repair('随手拍', wireName: 'repair'),
  finance('财务查询', wireName: 'finance'),
  dormitory('宿舍查询', wireName: 'dormitory'),
  libraryLoans('当前借阅', wireName: 'library_loans'),
  healthCloud(healthCloudTitle, wireName: 'health_cloud');

  const ShellUtility(this.title, {this.wireName});

  final String title;
  final String? wireName;

  bool get isProfileSubpage => this == settings || this == dataPrivacy;
}

class UiLibraryLoansConfig {
  const UiLibraryLoansConfig({
    required this.read,
    required this.renew,
    this.slot,
  });

  final LibraryLoansReader? read;
  final LibraryLoanRenewStarter? renew;
  final ResourceSlot<ReadResult<LibraryLoans>>? slot;
}

/// 主壳内的工具与校园服务二级页内容分发。
class UiShellUtilityBody extends StatelessWidget {
  const UiShellUtilityBody({
    required this.page,
    required this.scopeKey,
    required this.connecting,
    required this.bhpanBack,
    required this.bhpanAccess,
    required this.cloudPrintAccess,
    required this.ihomeService,
    required this.repairAccess,
    required this.writesEnabled,
    required this.healthCloudRead,
    required this.dormitoryRead,
    required this.financeService,
    required this.libraryLoans,
    required this.onLoadAppVersion,
    required this.onOpenAppLink,
    this.appUpdate,
    super.key,
  });

  final ShellUtility page;
  final Object scopeKey;
  final bool connecting;
  final BhpanBackHandle bhpanBack;
  final BhpanAccess bhpanAccess;
  final CloudPrintAccess? cloudPrintAccess;
  final IhomeService? ihomeService;
  final RepairAccess? repairAccess;
  final bool writesEnabled;
  final ReadHealthCloud? healthCloudRead;
  final ReadDormitory? dormitoryRead;
  final FinanceService? financeService;
  final UiLibraryLoansConfig libraryLoans;
  final Future<String?> Function()? onLoadAppVersion;
  final Future<bool> Function(AppLink)? onOpenAppLink;
  final AppUpdateControls? appUpdate;

  @override
  Widget build(BuildContext context) => switch (page) {
    ShellUtility.cloudPrint => CloudPrintView(
      key: ValueKey(scopeKey),
      access: cloudPrintAccess,
      connecting: connecting,
    ),
    ShellUtility.bhpan => BhpanView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      backHandle: bhpanBack,
      access: bhpanAccess,
    ),
    ShellUtility.ihome => IhomeView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      service: ihomeService,
    ),
    ShellUtility.repair => RepairView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      access: repairAccess,
      writesEnabled: writesEnabled,
    ),
    ShellUtility.healthCloud => HealthCloudView(read: healthCloudRead),
    ShellUtility.dormitory => DormitoryView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      read: dormitoryRead,
    ),
    ShellUtility.finance => FinanceView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      service: financeService,
    ),
    ShellUtility.libraryLoans when libraryLoans.read != null =>
      LibraryLoansView(
        key: ValueKey(scopeKey),
        read: libraryLoans.read!,
        renew: libraryLoans.renew,
        slot: libraryLoans.slot,
      ),
    ShellUtility.about => AboutView(
      loadVersion: onLoadAppVersion,
      openLink: onOpenAppLink,
      updateControls: appUpdate,
    ),
    _ => const SizedBox.shrink(),
  };
}
