import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../agenda/format.dart' show AgendaAccess;
import '../coursework/spoc_classroom_access.dart' show SpocClassroomAccess;
import '../mail/access.dart' show MailAccess;
import '../../app/account/account_scope.dart';
import '../../app/app_service/settings.dart' show AppServiceControls;
import '../../app/navigation/shell_utility.dart' show ShellUtility;
import '../../common/error_card.dart' show uiShowDiagnosticsDialog;
import '../../shared/feature_catalog.dart';
import '../course_hub/navigation.dart' show CourseHubPage;
import '../../theme.dart';

typedef AssistantLink = ({String label, IconData icon, VoidCallback open});

/// 仅开放对应页面，不给助手诊断内容或导出接口。
final class AssistantPages {
  AssistantPages({
    required BuildContext context,
    this.courseHub,
    this.onRefreshCourseHub,
    required this.openHub,
    required this.data,
    required this.loans,
    String Function()? diagnostics,
  }) : showDiagnostics = diagnostics == null
           ? null
           : (() => uiShowDiagnosticsDialog(context, diagnostics));
  final VoidCallback? showDiagnostics;
  final ValueListenable<CourseHubSnapshot>? courseHub;
  final Future<void> Function()? onRefreshCourseHub;
  bool get hasCourseHub => courseHub != null;
  final void Function(CourseHubPage, [String?]) openHub;
  final bool data, loans;
}

/// 和主界面使用同一组偏好与导航回调。没有身份、密钥、授权、同步或账号清理能力。
final class AssistantShell {
  const AssistantShell({
    required this.current,
    this.appearance = const UiAppearanceSettings(),
    this.appService,
    this.onOpenAppLink,
    this.cacheAccountId,
    this.canClearBusinessCache = true,
    this.onClearBusinessCache,
    this.hasBhpan = false,
    this.hasCloudPrint = false,
    this.hasMail = false,
    this.mailAccess,
    this.hasRepair = false,
    this.hasFinance = false,
    this.hasDormitory = false,
    this.hasHealthCloud = false,
    this.canSaveReminder = false,
    this.classroomAccess,
    this.agendaAccess = const AgendaAccess(),
    this.account,
    this.pages,
    this.reminder,
    this.tab,
    this.feature,
    this.utility,
    this.resetRoute,
    this.resetRecent,
    this.resetBoya,
  });
  final bool Function() current;
  final UiAppearanceSettings appearance;
  final AppServiceControls? appService;
  final Future<bool> Function(AppLink)? onOpenAppLink;
  final String? cacheAccountId;
  final bool canClearBusinessCache;
  final Future<CacheClearOutcome> Function(String)? onClearBusinessCache;
  final bool hasBhpan;
  final bool hasCloudPrint;
  final bool hasMail;
  final MailAccess? mailAccess;
  final bool hasRepair;
  final bool hasFinance;
  final bool hasDormitory;
  final bool hasHealthCloud;
  final bool canSaveReminder;
  final SpocClassroomAccess? classroomAccess;
  final AgendaAccess agendaAccess;
  final AccountScopeControls? account;
  final AssistantPages? pages;
  final ({
    bool? enabled,
    YgdkReminderSettings? Function() value,
    Future<bool> Function(YgdkReminderSettings) save,
  })?
  reminder;
  bool get _canRemind =>
      featureAudience(
        FeatureId.ygdk,
      ).matches(account?.scope ?? initialAccountScope) &&
      reminder?.value() != null;
  final ValueChanged<int>? tab;
  final ValueChanged<FeatureId>? feature;
  final ValueChanged<ShellUtility>? utility;
  final Future<void> Function()? resetRoute, resetRecent, resetBoya;

  void openCourseHub(CourseHubPage page, [String? key]) =>
      pages?.openHub(page, key);

  Map<String, AssistantLink> get links {
    final scope = account?.scope ?? initialAccountScope;
    final destinations = <String, AssistantLink>{};
    void link(String command, String label, IconData icon, VoidCallback open) {
      destinations[command] = (
        label: label,
        icon: icon,
        open: () {
          if (current()) open();
        },
      );
    }

    final available = pages;
    if (available?.data == true && utility != null) {
      link(
        'privacy',
        '数据与隐私',
        Icons.privacy_tip_outlined,
        () => utility!(ShellUtility.dataPrivacy),
      );
    }
    if (tab != null) {
      for (final page in UiDestination.values) {
        if (page == UiDestination.settings || page == UiDestination.about) {
          continue;
        }
        link(page.name, page.label, page.icon, () => tab!(page.index));
      }
    }
    if (available?.showDiagnostics case final open?) {
      link('diagnostics', '诊断信息', Icons.bug_report_outlined, open);
    }
    if (available != null && available.hasCourseHub) {
      link(
        'assignments',
        '全部作业',
        Icons.assignment_outlined,
        () => openCourseHub(CourseHubPage.assignments),
      );
      link(
        'sources',
        '按来源浏览',
        Icons.list,
        () => openCourseHub(CourseHubPage.sources),
      );
    }
    if (utility != null) {
      final pages = {
        'settings': ShellUtility.settings,
        'about': ShellUtility.about,
        if (hasMail || mailAccess != null) 'mail': ShellUtility.mail,
        if (hasBhpan) 'drive': ShellUtility.bhpan,
        if (hasCloudPrint) 'printing': ShellUtility.cloudPrint,
        if (hasRepair) 'repair': ShellUtility.repair,
        if (hasFinance) 'finance': ShellUtility.finance,
        if (hasDormitory) 'dormitory': ShellUtility.dormitory,
        if (hasHealthCloud) 'health': ShellUtility.healthCloud,
        if (available?.loans == true) 'loans': ShellUtility.libraryLoans,
      };
      for (final MapEntry(key: key, value: target) in pages.entries) {
        link(key, target.title, Icons.open_in_new, () => utility!(target));
      }
    }
    if (feature != null) {
      for (final item in FeatureId.values) {
        if (!featureAudience(item).matches(scope)) continue;
        final command = switch (item) {
          FeatureId.bykc => 'boya',
          FeatureId.cgyy || FeatureId.hangzhouCgyy => 'venues',
          FeatureId.schedule ||
          FeatureId.exam ||
          FeatureId.grades ||
          FeatureId.classroom ||
          FeatureId.spoc ||
          FeatureId.judge ||
          FeatureId.libbook ||
          FeatureId.signin ||
          FeatureId.ygdk ||
          FeatureId.evaluation => item.name,
        };
        link(command, item.title, uiFeatureRegistration(item).icon, () {
          tab?.call(UiDestination.forFeature(item).index);
          feature!(item);
        });
      }
    }
    return destinations;
  }

  static const _nonBusinessCommands = {
    'privacy',
    'home',
    'study',
    'campus',
    'me',
    'diagnostics',
    'sources',
    'settings',
    'about',
  };

  /// 仅供「核对状态 / 去原页办理」兜底选择使用的业务页面，排除一级标签、设置、隐私、关于与诊断页。
  List<AssistantLink> get businessLinks => [
    for (final MapEntry(:key, :value) in links.entries)
      if (!_nonBusinessCommands.contains(key)) value,
  ];

  AssistantLink? destination(String command) {
    final campus =
        account?.scope.effectiveCampus ?? initialAccountScope.effectiveCampus;
    if (command == 'beijingRooms' || command == 'hangzhouSpaces') {
      final requested = command == 'beijingRooms'
          ? CampusArea.beijing
          : CampusArea.hangzhou;
      return requested == campus ? links['venues'] : null;
    }
    return links[command];
  }

  AssistantAction? setting(String setting, String choice) {
    const allowed = {
      'theme': {'light', 'dark', 'systemTheme'},
      'color': {'blue', 'indigo', 'teal', 'purple', 'rose', 'graphite'},
      'campus': {'autoCampus', 'beijing', 'hangzhou'},
      'reminder': {'enableReminder', 'disableReminder'},
      'telemetry': {'disableTelemetry'},
      'maintenance': {'resetRoute', 'resetRecent', 'resetBoya', 'clearCache'},
    };
    if (allowed[setting]?.contains(choice) != true) return null;
    final mode = const {
      'systemTheme': ThemeMode.system,
      'dark': ThemeMode.dark,
      'light': ThemeMode.light,
    }[choice];
    final accent = UbaaAccent.values.asNameMap()[choice];
    final preference = const {
      'beijing': CampusPreference.beijing,
      'hangzhou': CampusPreference.hangzhou,
      'autoCampus': CampusPreference.auto,
    }[choice];
    if (mode != null && appearance.onThemeModeChanged != null) {
      return AssistantAction(
        '将切换为${switch (mode) {
          ThemeMode.system => '跟随系统',
          ThemeMode.light => '浅色模式',
          ThemeMode.dark => '深色模式',
        }}。',
        () async {
          appearance.onThemeModeChanged!(mode);
          return '已应用$choice。';
        },
      );
    }
    if (accent != null && appearance.onAccentChanged != null) {
      return AssistantAction('将切换到${accent.label}主题色。', () async {
        appearance.onAccentChanged!(accent);
        return '已应用${accent.label}。';
      });
    }
    if (preference != null && account?.onCampusPreferenceChanged != null) {
      return AssistantAction(
        '将校区偏好设为${preference.label}，会改变本账号显示的校区服务和预约入口，不会修改学籍。',
        () async {
          await account!.onCampusPreferenceChanged!(preference);
          return '校区偏好已设为${preference.label}。';
        },
      );
    }
    if (_canRemind &&
        canSaveReminder &&
        (choice == 'enableReminder' || choice == 'disableReminder')) {
      final enabled = choice == 'enableReminder';
      return AssistantAction(
        '将${enabled ? '开启' : '关闭'}本账号首页的每周提醒，不会提交打卡或开启系统通知。',
        () async {
          final value = reminder?.value();
          if (value == null ||
              !await reminder!.save(
                value.copyWith(enabled: enabled, manualEnabled: enabled),
              )) {
            return null;
          }
          return enabled ? '已开启阳光打卡首页提醒。' : '已关闭阳光打卡首页提醒。';
        },
      );
    }
    return systemEffect(choice);
  }

  AssistantAction? systemEffect(String choice) {
    final owner = cacheAccountId;
    if (choice == 'clearCache' &&
        owner != null &&
        canClearBusinessCache &&
        onClearBusinessCache != null) {
      return AssistantAction(
        '清除本账号本机保存的课表、学校待办和查询缓存。保留登录、账号、本机日程和助手历史；下次查询需重新获取。',
        () async {
          final result = await onClearBusinessCache!(owner);
          if (!result.cacheReady) return '已清除，暂时无法保存新缓存。';
          return result.compacted && result.maintenanceError == null
              ? '缓存已清除。'
              : '已清除，部分空间稍后释放。';
        },
      );
    }
    final service = appService;
    if (choice == 'disableTelemetry' &&
        service != null &&
        service.view.available &&
        service.view.telemetryAllowed &&
        service.view.erase != AppServiceEraseStatus.running) {
      return AssistantAction('停止上传产品改进统计；不改变其他授权。', () async {
        await service.onTelemetryChanged(false);
        return '已关闭产品改进统计。';
      });
    }
    final local = {
      'resetRoute': (resetRoute, '重置连接池和自动路由探测状态，不更改账号。'),
      'resetBoya': (resetBoya, '恢复本账号的博雅筛选默认值，不会选退课程。'),
      'resetRecent': (resetRecent, '清空本账号的最近使用列表，不删除业务记录。'),
    };
    final pair = local[choice];
    if (pair != null && pair.$1 != null) {
      return AssistantAction(pair.$2, () async {
        await pair.$1!();
        return '已完成：$choice。';
      });
    }
    final link = const {
      'project': AppLink.project,
      'feedback': AppLink.feedback,
      'userGroup': AppLink.userGroup,
    }[choice];
    if (link != null && onOpenAppLink != null) {
      return AssistantAction(
        '将用系统浏览器打开 ${link.url}，不附加账号和对话数据。',
        () async => await onOpenAppLink!(link) ? '已请求系统打开${link.label}。' : null,
      );
    }
    return null;
  }
}
