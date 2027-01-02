import '../features/assistant/controls.dart';
import '../shared/feedback.dart';
import '../shared/loading.dart' show LoadingGlyph;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/services/cloud_sync.dart';
import 'package:ubaa_app/src/ui/theme.dart';
import '../common/section.dart';
import '../features/agenda/format.dart' show SystemCalendarSyncAccess;
import '../features/agenda/page/system_calendar_card.dart'
    show AgendaSystemCalendarCard;
import '../features/cloud_sync/format.dart' show CloudSyncSettingsTile;
import '../features/cloud_sync/scope.dart' show CloudSyncScope;
import '../settings/notifications_page.dart' show NotificationsSettingsPage;
import '../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import 'app_service/settings.dart' show AppServiceControls, AppServiceSettings;
import 'account/account_scope.dart' show AccountScopeScope;
import 'cache_settings.dart' show CacheSettings;
import 'account/campus_settings.dart' show CampusSettings;
import '../common/error_card.dart' show uiShowDiagnosticsDialog;
import '../shared/dialogs/confirmation.dart' show uiConfirmIrreversible;

class ProfileView extends StatelessWidget {
  const ProfileView({
    required this.user,
    this.appService,
    required this.onLogout,
    required this.onLogoutAndClearAccount,
    this.onReadDiagnostics,
    this.onResetNetworkRouting,
    this.settingsOnly = false,
    this.dataOnly = false,
    this.cacheAccountId,
    this.canClearBusinessCache = true,
    this.onReadCacheUsage,
    this.onClearBusinessCache,
    this.appearance = const UiAppearanceSettings(),
    this.cloudSync,
    this.bhpanService,
    this.onOpenBhpanFolder,
    this.notifications,
    this.systemCalendar,
  });

  final bool settingsOnly, dataOnly;
  final String? cacheAccountId;
  final bool canClearBusinessCache;
  final Future<BridgeCacheUsage> Function(String)? onReadCacheUsage;
  final Future<CacheClearOutcome> Function(String)? onClearBusinessCache;
  final UiAppearanceSettings appearance;
  final UserSummary? user;
  final CloudSyncService? cloudSync;
  final BhpanService? bhpanService;
  final VoidCallback? onOpenBhpanFolder;
  final NotificationAccess? notifications;
  final SystemCalendarSyncAccess? systemCalendar;

  /// 构建接入应用服务时由宿主提供；为 null 时不显示隐私与统计条目。
  final AppServiceControls? appService;
  final Future<void> Function() onLogout;
  final Future<void> Function() onLogoutAndClearAccount;
  final String Function()? onReadDiagnostics;
  final Future<void> Function()? onResetNetworkRouting;

  bool get hasDataSettings =>
      hasCache || appService != null || onReadDiagnostics != null;

  bool get hasCache =>
      cacheAccountId != null &&
      onReadCacheUsage != null &&
      onClearBusinessCache != null;

  Widget _themeModeTile() => LayoutBuilder(
    builder: (context, constraints) {
      final scaler = MediaQuery.textScalerOf(context);
      final picker = SegmentedButton<ThemeMode>(
        key: const ValueKey('theme-mode'),
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: ThemeMode.system, label: Text('跟随系统')),
          ButtonSegment(value: ThemeMode.light, label: Text('浅色')),
          ButtonSegment(value: ThemeMode.dark, label: Text('深色')),
        ],
        selected: {appearance.themeMode},
        onSelectionChanged: switch (appearance.onThemeModeChanged) {
          null => null,
          final changed => (value) => changed(value.single),
        },
      );
      // 宽屏把选择放在行尾，窄态改为整行上下排版，避免塞入被 leading 挤偏的 subtitle。
      final inline = constraints.maxWidth >= scaler.scale(600);
      if (inline) {
        return ListTile(
          leading: const Icon(Icons.palette_outlined),
          title: const Text('外观主题'),
          trailing: SizedBox(width: scaler.scale(300), child: picker),
        );
      }
      final theme = Theme.of(context);
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.palette_outlined,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 16),
                Expanded(child: Text('外观主题', style: theme.textTheme.bodyLarge)),
              ],
            ),
            const SizedBox(height: 12),
            picker,
          ],
        ),
      );
    },
  );

  void _openSystemCalendarSheet(
    BuildContext context,
    SystemCalendarSyncAccess cal, {
    required bool allowOpenNotifications,
  }) {
    final notify = notifications;
    unawaited(
      showUiSheet<void>(
        context,
        builder: (sheetContext) => UiSheetBody(
          title: '系统日历同步',
          children: [
            AgendaSystemCalendarCard(
              access: cal,
              notificationsState: notify?.state,
              onOpenNotifications: allowOpenNotifications && notify != null
                  ? () {
                      Navigator.of(sheetContext).pop();
                      _openNotificationsPage(context, notify);
                    }
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  void _openNotificationsPage(BuildContext context, NotificationAccess notify) {
    final cal = systemCalendar;
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (pageContext) => NotificationsSettingsPage(
            access: notify,
            systemCalendar: cal,
            onOpenSystemCalendar: cal == null
                ? null
                : () => _openSystemCalendarSheet(
                    pageContext,
                    cal,
                    allowOpenNotifications: false,
                  ),
          ),
        ),
      ),
    );
  }

  static String _notificationSubtitle(
    NotificationState state,
    SystemCalendarSyncState? calendarState,
  ) {
    if (state.ephemeralDisabled) return '临时模式下不可用';
    if (state.capabilityProbeFailed || state.settingsLoadFailed) {
      return '无法读取通知状态';
    }
    if (!state.enabled) return '已关闭';
    if (state.syncing) return '正在同步提醒…';
    if (state.calendarFallbackActive) {
      final calDenied =
          calendarState?.phase == SystemCalendarSyncPhase.permissionDenied;
      final calReady = calendarState == null
          ? state.calendarSyncEnabled
          : calendarState.settings.enabled &&
                !calDenied &&
                calendarState.phase != SystemCalendarSyncPhase.error &&
                calendarState.errorMessage == null;
      if (calReady) return '已开启 · 系统日历提醒';
      return calDenied ? '日历权限未开启' : '需开启系统日历同步';
    }
    if (!state.capabilities.permissionGranted) return '未开启系统通知权限';
    if (state.scheduledCount > 0) return '已开启 · 已排期 ${state.scheduledCount} 条';
    return '已开启';
  }

  static String _systemCalendarSubtitle(SystemCalendarSyncState state) {
    if (state.phase == SystemCalendarSyncPhase.syncing) {
      return '正在写入「UBAA 日程」…';
    }
    if (state.phase == SystemCalendarSyncPhase.permissionDenied) {
      return '未获得日历权限';
    }
    if (state.phase == SystemCalendarSyncPhase.error) {
      return '同步失败，点此重试';
    }
    if (!state.settings.enabled) {
      return '已关闭 · 单向写入「UBAA 日程」';
    }
    if (state.phase == SystemCalendarSyncPhase.synced) {
      return state.skippedCount > 0
          ? '已同步 ${state.syncedCount} 项，${state.skippedCount} 项跳过'
          : '已同步 ${state.syncedCount} 项';
    }
    return '已开启 · 等待首次同步';
  }

  Widget _buildRemindersAndSyncSection(BuildContext context) {
    final notify = notifications;
    final cal = systemCalendar;
    final sync = cloudSync ?? CloudSyncScope.maybeOf(context);
    final listenables = <Listenable>[?notify?.state, ?cal?.state];
    Widget buildContent() {
      final rows = <Widget>[
        if (notify != null && notify.state.value.supportedOnPlatform)
          ListTile(
            key: const ValueKey('settings-notifications'),
            leading: const Icon(Icons.notifications_outlined),
            title: const Text('通知与提醒'),
            subtitle: Text(
              _notificationSubtitle(notify.state.value, cal?.state.value),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openNotificationsPage(context, notify),
          ),
        if (cal != null)
          ListTile(
            key: const ValueKey('settings-system-calendar'),
            leading: const Icon(Icons.event_note_outlined),
            title: const Text('系统日历同步'),
            subtitle: Text(_systemCalendarSubtitle(cal.state.value)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openSystemCalendarSheet(
              context,
              cal,
              allowOpenNotifications: true,
            ),
          ),
        if (sync != null)
          CloudSyncSettingsTile(
            service: sync,
            title: '北航云盘同步',
            onTap: () => unawaited(
              CloudSyncScope.openPage(
                context,
                service: sync,
                bhpanService: bhpanService,
                onOpenBhpanFolder: onOpenBhpanFolder,
              ),
            ),
          ),
      ];
      if (rows.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const UiSectionTitle('提醒与同步'),
          Card(
            child: Column(
              children: [
                for (var i = 0; i < rows.length; i++) ...[
                  if (i > 0) const Divider(height: 1, indent: 16),
                  rows[i],
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
      );
    }

    if (listenables.isEmpty) return buildContent();
    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (_, _) => buildContent(),
    );
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: UbaaTheme.pageInsets(context, top: 8),
    children: [
      if (settingsOnly) ...[
        _buildRemindersAndSyncSection(context),
        if (AssistantControls.maybeOf(context) != null) ...[
          const UiSectionTitle('校园助手'),
          const AssistantSettingsCard(),
          const SizedBox(height: 16),
        ],
        const UiSectionTitle('个性化'),
        Card(
          child: Column(
            children: [
              _themeModeTile(),
              const Divider(height: 1, indent: 16),
              _AccentTile(
                selected: appearance.accent,
                onChanged: appearance.onAccentChanged,
              ),
              const Divider(height: 1, indent: 16),
              SwitchListTile(
                key: const ValueKey('adjust-midnight-deadline'),
                secondary: const Icon(Icons.schedule_outlined),
                title: const Text('00:00 截止显示为前一天 23:59'),
                subtitle: const Text('仅调整截止时间显示，不影响实际截止判定'),
                value: appearance.adjustMidnightDeadline,
                onChanged: appearance.onAdjustMidnightDeadlineChanged,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (AccountScopeScope.maybeOf(context) case final controls?) ...[
          const UiSectionTitle('校区设置'),
          CampusSettings(controls: controls),
          const SizedBox(height: 16),
        ],
      ],
      if ((settingsOnly || dataOnly) && hasDataSettings) ...[
        if (settingsOnly) const UiSectionTitle('数据与隐私'),
        // 缓存、统计与诊断合在一张卡片里。
        Card(
          child: Column(
            children: [
              if (hasCache)
                CacheSettings(
                  accountId: cacheAccountId!,
                  read: onReadCacheUsage!,
                  clear: onClearBusinessCache!,
                  enabled: canClearBusinessCache,
                  inCard: false,
                ),
              // 未接入应用服务的构建不显示统计开关。
              if (appService case final controls?) ...[
                if (hasCache) const Divider(height: 1, indent: 16),
                AppServiceSettings(controls: controls),
              ],
              if (onReadDiagnostics != null) ...[
                if (hasCache || appService != null)
                  const Divider(height: 1, indent: 16),
                ListTile(
                  leading: const Icon(Icons.bug_report_outlined),
                  title: const Text('诊断信息'),
                  subtitle: const Text('遇到问题时导出已默认遮蔽敏感信息的完整诊断'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () =>
                      uiShowDiagnosticsDialog(context, onReadDiagnostics!),
                ),
              ],
            ],
          ),
        ),
      ],
      if (settingsOnly) ...[
        if (hasDataSettings) const SizedBox(height: 16),
        const UiSectionTitle('账号'),
        Card(
          child: Column(
            children: [
              ListTile(
                key: const ValueKey('settings-logout'),
                leading: const Icon(Icons.logout),
                title: const Text('退出登录'),
                onTap: () => unawaited(onLogout()),
              ),
              const Divider(height: 1, indent: 16),
              ListTile(
                leading: Icon(
                  Icons.delete_outline,
                  color: Theme.of(context).colorScheme.error,
                ),
                title: Text(
                  '退出并清除本机数据',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                onTap: () => _confirmClearAccount(context),
              ),
            ],
          ),
        ),
        if (onResetNetworkRouting case final reset?) ...[
          const SizedBox(height: 16),
          const UiSectionTitle('诊断与排障'),
          Card(child: _ResetNetworkRoutingTile(onReset: reset)),
        ],
      ],
    ],
  );

  Future<void> _confirmClearAccount(BuildContext context) async {
    final confirmed = await uiConfirmIrreversible(
      context,
      title: '退出并清除数据？',
      message:
          '这会退出登录，删除当前账号在本机的全部缓存、自建日程、偏好设置、保存的密码、模型服务配置、API 密钥、AI 对话和个人记忆。学校服务器上的数据和云盘备份不受影响。',
      action: '退出并清除',
      danger: true,
    );
    // 账号切换或退出已销毁原页面时，旧确认不得清理后来登录的账号。
    if (confirmed && context.mounted) {
      // 登录页替换资料页后，根Messenger仍可说明本机文件清理失败。
      final messenger = ScaffoldMessenger.maybeOf(context);
      try {
        await onLogoutAndClearAccount();
      } on Object catch (error) {
        if (messenger?.mounted == true) {
          UbaaFeedback.showOn(
            messenger!,
            error is UiError && error.code == UbaaErrorCode.operationConflict
                ? error.message
                : '部分本机数据未清除，请重试',
            kind: UbaaFeedbackKind.error,
          );
        }
      }
    }
  }
}

class _ResetNetworkRoutingTile extends StatefulWidget {
  const _ResetNetworkRoutingTile({required this.onReset});
  final Future<void> Function() onReset;

  @override
  State<_ResetNetworkRoutingTile> createState() =>
      _ResetNetworkRoutingTileState();
}

class _ResetNetworkRoutingTileState extends State<_ResetNetworkRoutingTile> {
  bool _resetting = false;

  Future<void> _handleReset() async {
    if (_resetting) return;
    setState(() => _resetting = true);
    try {
      await widget.onReset();
      if (mounted) {
        UbaaFeedback.show(
          context,
          '网络连接与路由状态已重置',
          kind: UbaaFeedbackKind.success,
        );
      }
    } on Object catch (error) {
      if (mounted) {
        UbaaFeedback.showError(context, '重置失败，请重试', error);
      }
    } finally {
      if (mounted) setState(() => _resetting = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListTile(
    key: const ValueKey('settings-reset-network-routing'),
    leading: const Icon(Icons.settings_backup_restore_outlined),
    title: const Text('重置网络连接与路由状态'),
    subtitle: const Text('重置连接池与自动路由探测状态'),
    trailing: _resetting ? const LoadingGlyph() : null,
    enabled: !_resetting,
    onTap: _resetting ? null : () => unawaited(_handleReset()),
  );
}

/// 主题色预设：色块展示当前明暗下的实际主色，宽屏放在行尾，窄态改为整行上下排版。
class _AccentTile extends StatelessWidget {
  const _AccentTile({required this.selected, required this.onChanged});
  final UbaaAccent selected;
  final ValueChanged<UbaaAccent>? onChanged;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context);
      // 触控区已含圆点间距，整行宽度可让六个色块排成一行，避免被 leading 挤成 5+1 孤儿圆点。
      final swatches = Wrap(
        children: [
          for (final accent in UbaaAccent.values)
            _AccentSwatch(
              key: ValueKey('accent-${accent.name}'),
              accent: accent,
              selected: accent == selected,
              onTap: onChanged == null ? null : () => onChanged!(accent),
            ),
        ],
      );
      final inline = constraints.maxWidth >= scale.scale(600);
      if (inline) {
        return ListTile(
          leading: const Icon(Icons.format_color_fill_outlined),
          title: const Text('主题色'),
          subtitle: Text(selected.label),
          trailing: swatches,
        );
      }
      final theme = Theme.of(context);
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.format_color_fill_outlined,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 16),
                Expanded(child: Text('主题色', style: theme.textTheme.bodyLarge)),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    selected.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            swatches,
          ],
        ),
      );
    },
  );
}

class _AccentSwatch extends StatelessWidget {
  const _AccentSwatch({
    super.key,
    required this.accent,
    required this.selected,
    required this.onTap,
  });
  final UbaaAccent accent;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fill = UbaaTheme.accentPrimary(accent, colors.brightness);
    final mark = ThemeData.estimateBrightnessForColor(fill) == Brightness.dark
        ? Colors.white
        : Colors.black;
    return Semantics(
      button: true,
      selected: selected,
      label: accent.label,
      child: Tooltip(
        message: accent.label,
        excludeFromSemantics: true,
        child: InkResponse(
          onTap: onTap,
          radius: 24,
          child: SizedBox.square(
            dimension: 44,
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: fill,
                  shape: BoxShape.circle,
                  // 选中项外加一圈正文色描边，不只靠对钩区分。
                  border: Border.all(
                    color: selected ? colors.onSurface : Colors.transparent,
                    width: 2,
                    strokeAlign: BorderSide.strokeAlignOutside,
                  ),
                ),
                child: selected
                    ? Icon(Icons.check, size: 18, color: mark)
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
