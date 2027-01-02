import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../features/bhpan/view.dart';
import '../../features/cloud_print/access.dart';
import '../../features/cloud_print/view.dart';
import '../../features/dormitory/view.dart';
import '../../features/finance/view.dart';
import '../../features/health_cloud/view.dart';
import '../../features/ihome/view.dart';
import '../../features/library_loans/view.dart';
import '../../features/mail/access.dart';
import '../../features/mail/view.dart';
import '../../features/repair/access.dart';
import '../../features/repair/view.dart';
import '../../write_callbacks.dart' show LibraryLoanRenewStarter;
import '../about.dart';
import '../app_service/update_controls.dart' show AppUpdateControls;

/// 主壳向工具二级页转发的深链刷新与定位信号（一次性消费，防止普通再入重放）。
final class UtilityLaunchRequest {
  UtilityLaunchRequest({
    required this.id,
    this.forceRefresh = false,
    this.openUid,
    VoidCallback? onConsume,
  }) : _onConsume = onConsume;

  final int id;
  final bool forceRefresh;
  final String? openUid;
  final VoidCallback? _onConsume;
  bool _consumed = false;

  bool get isConsumed => _consumed;

  /// 消费本次启动请求；仅首次调用返回 `true`，并通知壳层清除滞留值。
  bool consume() {
    if (_consumed) return false;
    _consumed = true;
    _onConsume?.call();
    return true;
  }
}

/// 校园页与首页快捷入口共享的校园服务展示元数据。
final class ShellUtilityEntry {
  const ShellUtilityEntry({
    required this.icon,
    required this.description,
    this.shortTitle,
    this.audience = FeatureAudience.all,
    this.campusAfterFeature,
  });

  final IconData icon;
  final String description;
  final String? shortTitle;
  final FeatureAudience audience;
  final FeatureId? campusAfterFeature;
}

/// 主壳内可打开的工具与校园服务二级页类型。
enum ShellUtility {
  settings('设置'),
  dataPrivacy('数据与隐私'),
  about('关于'),
  bhpan(
    '云盘',
    wireName: 'bhpan',
    campusEntry: ShellUtilityEntry(
      icon: Icons.cloud_outlined,
      description: '文档库、文件管理、分享与回收站',
    ),
  ),
  mail(
    '校园邮箱',
    wireName: 'mail',
    campusEntry: ShellUtilityEntry(
      shortTitle: '邮箱',
      icon: Icons.mail_outline,
      description: '查收、搜索、回复与撰写北航校园邮件',
    ),
  ),
  cloudPrint(
    '图书馆云打印',
    wireName: 'cloud_print',
    campusEntry: ShellUtilityEntry(
      shortTitle: '云打印',
      icon: Icons.print_outlined,
      description: '上传待打印文件、下载已扫描文档',
    ),
  ),
  ihome(
    'iHome',
    wireName: 'ihome',
    campusEntry: ShellUtilityEntry(
      icon: Icons.forum_outlined,
      description: '校园诉求、回复与公告',
    ),
  ),
  repair(
    '随手拍',
    wireName: 'repair',
    campusEntry: ShellUtilityEntry(
      icon: Icons.build_outlined,
      description: '报修、咨询诉求与评价',
    ),
  ),
  finance(
    '财务查询',
    wireName: 'finance',
    campusEntry: ShellUtilityEntry(
      shortTitle: '财务',
      icon: Icons.account_balance_wallet_outlined,
      description: '酬金、助学金等收入发放记录',
    ),
  ),
  dormitory(
    '宿舍查询',
    wireName: 'dormitory',
    campusEntry: ShellUtilityEntry(
      shortTitle: '宿舍',
      icon: Icons.home_outlined,
      description: '宿舍位置、空调和照明剩余电量',
    ),
  ),
  libraryLoans('当前借阅', wireName: 'library_loans'),
  healthCloud(
    healthCloudTitle,
    wireName: 'health_cloud',
    campusEntry: ShellUtilityEntry(
      icon: Icons.monitor_heart_outlined,
      description: '查看体测成绩',
      audience: FeatureAudience.undergraduate,
      campusAfterFeature: FeatureId.ygdk,
    ),
  );

  const ShellUtility(this.title, {this.wireName, this.campusEntry});

  final String title;
  final String? wireName;
  final ShellUtilityEntry? campusEntry;

  String get shortTitle => campusEntry?.shortTitle ?? title;

  FeatureAudience get audience => campusEntry?.audience ?? FeatureAudience.all;

  bool get isProfileSubpage => this == settings || this == dataPrivacy;

  static ShellUtility fromLaunchUtility(AppLaunchUtility target) =>
      switch (target) {
        AppLaunchUtility.settings => ShellUtility.settings,
        AppLaunchUtility.dataPrivacy => ShellUtility.dataPrivacy,
        AppLaunchUtility.about => ShellUtility.about,
        AppLaunchUtility.bhpan => ShellUtility.bhpan,
        AppLaunchUtility.mail => ShellUtility.mail,
        AppLaunchUtility.cloudPrint => ShellUtility.cloudPrint,
        AppLaunchUtility.ihome => ShellUtility.ihome,
        AppLaunchUtility.repair => ShellUtility.repair,
        AppLaunchUtility.finance => ShellUtility.finance,
        AppLaunchUtility.dormitory => ShellUtility.dormitory,
        AppLaunchUtility.libraryLoans => ShellUtility.libraryLoans,
        AppLaunchUtility.healthCloud => ShellUtility.healthCloud,
      };

  /// 校园页与首页快捷入口共享的校园服务顺序。
  static const campusServices = <ShellUtility>[
    mail,
    ihome,
    repair,
    bhpan,
    cloudPrint,
    dormitory,
    finance,
    healthCloud,
  ];

  /// 当前账号作用域与可用服务开关下，返回有序的校园服务入口列表。
  static List<ShellUtility> visibleCampusServices({
    required AccountScope scope,
    bool cloudPrint = false,
    bool dormitory = false,
    bool finance = false,
    bool healthCloud = false,
    bool repair = false,
  }) {
    bool enabled(ShellUtility utility) => switch (utility) {
      ShellUtility.cloudPrint => cloudPrint,
      ShellUtility.dormitory => dormitory,
      ShellUtility.finance => finance,
      ShellUtility.healthCloud => healthCloud,
      ShellUtility.repair => repair,
      ShellUtility.mail || ShellUtility.ihome || ShellUtility.bhpan => true,
      _ => false,
    };
    return [
      for (final utility in campusServices)
        if (enabled(utility) && utility.audience.matches(scope)) utility,
    ];
  }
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
    this.bhpanInitialPath = const [],
    required this.cloudPrintAccess,
    required this.ihomeService,
    this.mailAccess,
    required this.repairAccess,
    required this.writesEnabled,
    required this.healthCloudRead,
    required this.dormitoryRead,
    required this.financeService,
    required this.libraryLoans,
    required this.onLoadAppVersion,
    required this.onOpenAppLink,
    this.store,
    this.appUpdate,
    this.launchRequest,
    super.key,
  });

  final ShellUtility page;
  final Object scopeKey;
  final bool connecting;
  final ResourceStore? store;
  final BhpanBackHandle bhpanBack;
  final BhpanAccess bhpanAccess;
  final List<String> bhpanInitialPath;
  final CloudPrintAccess? cloudPrintAccess;
  final IhomeService? ihomeService;
  final MailAccess? mailAccess;
  final RepairAccess? repairAccess;
  final bool writesEnabled;
  final ReadHealthCloud? healthCloudRead;
  final ReadDormitory? dormitoryRead;
  final FinanceService? financeService;
  final UiLibraryLoansConfig libraryLoans;
  final Future<String?> Function()? onLoadAppVersion;
  final Future<bool> Function(AppLink)? onOpenAppLink;
  final AppUpdateControls? appUpdate;
  final ValueListenable<UtilityLaunchRequest?>? launchRequest;

  @override
  Widget build(BuildContext context) => switch (page) {
    ShellUtility.cloudPrint => CloudPrintView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      access: cloudPrintAccess,
      connecting: connecting,
    ),
    ShellUtility.bhpan => BhpanView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      backHandle: bhpanBack,
      access: bhpanAccess,
      initialPath: bhpanInitialPath,
    ),
    ShellUtility.ihome => IhomeView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      service: ihomeService,
      store: store,
    ),
    ShellUtility.mail => MailFeatureView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      access: mailAccess,
      launchRequest: launchRequest,
    ),
    ShellUtility.repair => RepairView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      access: repairAccess,
      store: store,
      writesEnabled: writesEnabled,
    ),
    ShellUtility.healthCloud => HealthCloudView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      read: healthCloudRead,
      store: store,
    ),
    ShellUtility.dormitory => DormitoryView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      read: dormitoryRead,
      slot: store?.dynamicSlot<ReadResult<DormitorySnapshot>>(
        const DormitoryKey(),
      ),
      store: store,
      launchRequest: launchRequest,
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
        launchRequest: launchRequest,
      ),
    ShellUtility.about => AboutView(
      loadVersion: onLoadAppVersion,
      openLink: onOpenAppLink,
      updateControls: appUpdate,
    ),
    _ => const SizedBox.shrink(),
  };
}
