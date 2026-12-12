import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../app/account/account_scope.dart';
import '../../app/navigation/shell_inputs.dart';
import '../../common/error_card.dart' show uiShowDiagnosticsDialog;
import '../../shared/feature_catalog.dart';
import '../course_hub/navigation.dart' show CourseHubPage;
import '../../theme.dart';
import '../health_cloud/view.dart' show healthCloudTitle;
import 'guide.dart';

/// 仅开放对应页面，不给助手诊断内容或导出接口。
final class GuidePages {
  GuidePages({
    required BuildContext context,
    required this.hub,
    required this.openHub,
    required this.data,
    required this.loans,
    String Function()? diagnostics,
  }) : showDiagnostics = diagnostics == null
           ? null
           : (() => uiShowDiagnosticsDialog(context, diagnostics));
  final VoidCallback? showDiagnostics;
  final ShellCourseHubInputs hub;
  final void Function(CourseHubPage, [String?]) openHub;
  final bool data, loans;

  VoidCallback hubPage(CourseHubPage page) =>
      () => openHub(page);
  void openCourse(String key) => openHub(CourseHubPage.course, key);
}

/// 和主界面使用同一组偏好与导航回调。没有身份、密钥、授权、同步或账号清理能力。
final class GuideShell {
  const GuideShell({
    required this.current,
    this.app = const ShellAppInputs(),
    this.cache = const ShellCacheInputs(),
    this.campus = const ShellCampusInputs(),
    this.files = const ShellFileInputs(),
    this.details = const ShellDetailInputs(),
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
  final ShellAppInputs app;
  final ShellCacheInputs cache;
  final ShellCampusInputs campus;
  final ShellFileInputs files;
  final ShellDetailInputs details;
  final AccountScopeControls? account;
  final GuidePages? pages;
  final ({
    bool? enabled,
    YgdkReminderSettings? Function() value,
    Future<bool> Function(YgdkReminderSettings) save,
  })?
  reminder;
  bool get _canRemind =>
      featureAudience(
        FeatureId.ygdk,
      ).matches(account?.scope ?? AccountScope.initial) &&
      reminder?.value() != null;
  final ValueChanged<int>? tab;
  final ValueChanged<FeatureId>? feature;
  final ValueChanged<String>? utility;
  final Future<void> Function()? resetRoute, resetRecent, resetBoya;

  Map<AiGuideCommand, AssistantLink> get links {
    final scope = account?.scope ?? AccountScope.initial;
    final destinations = <AiGuideCommand, AssistantLink>{};
    void link(
      AiGuideCommand command,
      String label,
      IconData icon,
      VoidCallback open,
    ) {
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
        AiGuideCommand.privacy,
        '数据与隐私',
        Icons.privacy_tip_outlined,
        () => utility!('数据与隐私'),
      );
    }
    if (tab != null) {
      for (final page in UiDestination.values) {
        if (page == UiDestination.settings) continue;
        link(
          AiGuideCommand.values.byName(page.name),
          page.label,
          page.icon,
          () => tab!(page.index),
        );
      }
    }
    if (available?.showDiagnostics case final open?) {
      link(AiGuideCommand.diagnostics, '诊断信息', Icons.bug_report_outlined, open);
    }
    if (available != null && available.hub.courseHub != null) {
      link(
        AiGuideCommand.assignments,
        '全部作业',
        Icons.assignment_outlined,
        available.hubPage(CourseHubPage.assignments),
      );
      link(
        AiGuideCommand.sources,
        '按来源浏览',
        Icons.list,
        available.hubPage(CourseHubPage.sources),
      );
    }
    if (utility != null) {
      final pages = {
        AiGuideCommand.settings: '设置',
        AiGuideCommand.profile: '我的资料',
        AiGuideCommand.about: '关于',
        if (files.bhpanService != null) AiGuideCommand.drive: '云盘',
        if (files.cloudPrintService != null) AiGuideCommand.printing: '图书馆云打印',
        if (campus.ihomeService != null) AiGuideCommand.ihome: 'iHome',
        if (campus.financeService != null) AiGuideCommand.finance: '财务查询',
        if (campus.healthCloudRead != null)
          AiGuideCommand.health: healthCloudTitle,
        if (available?.loans == true) AiGuideCommand.loans: '当前借阅',
      };
      for (final MapEntry(key: key, value: label) in pages.entries) {
        link(key, label, Icons.open_in_new, () => utility!(label));
      }
    }
    if (feature != null) {
      for (final item in FeatureId.values) {
        if (!featureAudience(item).matches(scope)) continue;
        final command = switch (item) {
          FeatureId.bykc => AiGuideCommand.boya,
          FeatureId.cgyy || FeatureId.hangzhouCgyy => AiGuideCommand.venues,
          FeatureId.schedule => AiGuideCommand.schedule,
          FeatureId.exam => AiGuideCommand.exam,
          FeatureId.grades => AiGuideCommand.grades,
          FeatureId.classroom => AiGuideCommand.classroom,
          FeatureId.spoc => AiGuideCommand.spoc,
          FeatureId.judge => AiGuideCommand.judge,
          FeatureId.libbook => AiGuideCommand.libbook,
          FeatureId.signin => AiGuideCommand.signin,
          FeatureId.ygdk => AiGuideCommand.ygdk,
          FeatureId.evaluation => AiGuideCommand.evaluation,
        };
        link(command, item.title, uiFeatureRegistration(item).icon, () {
          tab?.call(UiDestination.forFeature(item).index);
          feature!(item);
        });
      }
    }
    return destinations;
  }

  AssistantLink? destination(AiGuideCommand command) {
    final campus =
        account?.scope.effectiveCampus ?? AccountScope.initial.effectiveCampus;
    if (command == AiGuideCommand.beijingRooms ||
        command == AiGuideCommand.hangzhouSpaces) {
      final requested = command == AiGuideCommand.beijingRooms
          ? CampusArea.beijing
          : CampusArea.hangzhou;
      return requested == campus ? links[AiGuideCommand.venues] : null;
    }
    return links[command];
  }

  Future<String?> inspect(AiGuideCommand command) async {
    if (!current()) return null;
    final appearance = app.appearance;
    final owner = cache.cacheAccountId;
    if (command == AiGuideCommand.cacheUsage && owner != null) {
      final usage = await cache.onReadCacheUsage?.call(owner);
      if (usage == null || usage.accountId != owner || !current()) return null;
      String size(int bytes) => '${(bytes / 1048576).toStringAsFixed(2)} MiB';
      return '${usage.entryCount} 项，内容 ${size(usage.contentBytes)}，数据库 ${size(usage.databaseBytes)}，可复用 ${size(usage.reusableBytes)}。';
    }
    if (command == AiGuideCommand.version) return app.onLoadAppVersion?.call();
    if (command == AiGuideCommand.appearance) {
      final label = switch (appearance.themeMode) {
        ThemeMode.dark => '深色',
        ThemeMode.light => '浅色',
        ThemeMode.system => '跟随系统',
      };
      return '$label · ${appearance.accent.label}';
    }
    if (command == AiGuideCommand.campusPreference && account != null) {
      final scope = account!.scope;
      return '${scope.campusPreference.label} · 当前生效：${scope.effectiveCampus.label}';
    }
    if (command == AiGuideCommand.reminderStatus &&
        _canRemind &&
        reminder?.enabled != null) {
      return reminder!.enabled! ? '已开启' : '已关闭';
    }
    if (command == AiGuideCommand.telemetry) {
      final view = app.appService?.view;
      if (view == null || !view.available) return null;
      return view.telemetryAllowed &&
              view.consent == AppServiceConsent.agreed &&
              view.telemetryEnabled
          ? '已开启'
          : '已关闭';
    }
    return null;
  }

  GuideEffect? effect(AiGuideCommand c) {
    final appearance = app.appearance;
    final mode = const {
      AiGuideCommand.systemTheme: ThemeMode.system,
      AiGuideCommand.dark: ThemeMode.dark,
      AiGuideCommand.light: ThemeMode.light,
    }[c];
    final accent = UbaaAccent.values.asNameMap()[c.name];
    final preference = const {
      AiGuideCommand.beijing: CampusPreference.beijing,
      AiGuideCommand.hangzhou: CampusPreference.hangzhou,
      AiGuideCommand.autoCampus: CampusPreference.auto,
    }[c];
    if (mode != null && appearance.onThemeModeChanged != null) {
      return GuideEffect('将改变本设备上的应用外观。', () async {
        appearance.onThemeModeChanged!(mode);
        return '已应用${c.label}。';
      });
    }
    if (accent != null && appearance.onAccentChanged != null) {
      return GuideEffect('将改变本设备上的应用主题色。', () async {
        appearance.onAccentChanged!(accent);
        return '已应用${accent.label}。';
      });
    }
    if (preference != null && account?.onCampusPreferenceChanged != null) {
      return GuideEffect('会改变本账号显示的校区服务和预约入口，不会修改学籍。', () async {
        await account!.onCampusPreferenceChanged!(preference);
        return '校区偏好已设为${preference.label}。';
      });
    }
    if (_canRemind &&
        details.ygdkAccess.saveReminder != null &&
        (c == AiGuideCommand.enableReminder ||
            c == AiGuideCommand.disableReminder)) {
      final enabled = c == AiGuideCommand.enableReminder;
      return GuideEffect('仅改变本账号首页的每周提醒，不会提交打卡或开启系统通知。', () async {
        final value = reminder?.value();
        if (value == null ||
            !await reminder!.save(
              value.copyWith(enabled: enabled, manualEnabled: enabled),
            )) {
          return null;
        }
        return enabled ? '已开启阳光打卡首页提醒。' : '已关闭阳光打卡首页提醒。';
      });
    }
    return _systemEffect(c);
  }

  GuideEffect? _systemEffect(AiGuideCommand c) {
    final owner = cache.cacheAccountId;
    if (c == AiGuideCommand.clearCache &&
        owner != null &&
        cache.canClearBusinessCache &&
        cache.onClearBusinessCache != null) {
      return GuideEffect(
        '清除本账号本机保存的课表、学校待办和查询缓存。保留登录、账号、本机日程和助手历史；下次查询需重新获取。',
        () async {
          final result = await cache.onClearBusinessCache!(owner);
          if (!result.cacheReady) return '已清除，暂时无法保存新缓存。';
          return result.compacted && result.maintenanceError == null
              ? '缓存已清除。'
              : '已清除，部分空间稍后释放。';
        },
        danger: true,
      );
    }
    final service = app.appService;
    if (c == AiGuideCommand.disableTelemetry &&
        service != null &&
        service.view.available &&
        service.view.telemetryAllowed &&
        service.view.erase != AppServiceEraseStatus.running) {
      return GuideEffect('停止上传产品改进统计；不改变其他授权。', () async {
        await service.onTelemetryChanged(false);
        return '已关闭产品改进统计。';
      });
    }
    final local = {
      AiGuideCommand.resetRoute: (resetRoute, '重置连接池和自动路由探测状态，不更改账号。'),
      AiGuideCommand.resetBoya: (resetBoya, '恢复本账号的博雅筛选默认值，不会选退课程。'),
      AiGuideCommand.resetRecent: (resetRecent, '清空本账号的最近使用列表，不删除业务记录。'),
    };
    final pair = local[c];
    if (pair != null && pair.$1 != null) {
      return GuideEffect(pair.$2, () async {
        await pair.$1!();
        return '已完成：${c.label}。';
      });
    }
    final link = const {
      AiGuideCommand.project: AppLink.project,
      AiGuideCommand.feedback: AppLink.feedback,
      AiGuideCommand.userGroup: AppLink.userGroup,
    }[c];
    if (link != null && app.onOpenAppLink != null) {
      return GuideEffect(
        '将用系统浏览器打开 ${link.url}，不附加账号和对话数据。',
        () async =>
            await app.onOpenAppLink!(link) ? '已请求系统打开${link.label}。' : null,
      );
    }
    return null;
  }
}

class GuideEffect {
  const GuideEffect(this.impact, this.run, {this.danger = false});
  final String impact;
  final Future<String?> Function() run;
  final bool danger;
}
