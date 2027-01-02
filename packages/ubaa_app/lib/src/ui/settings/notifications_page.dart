import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../common/section.dart';
import '../shared/feedback.dart';
import '../shared/layout/sub_page_scaffold.dart';
import '../theme.dart';

/// 通知与提醒设置页（本地定时提醒、隐私与免打扰、日历防双响/降级状态与后台推送偏好）。
class NotificationsSettingsPage extends StatelessWidget {
  const NotificationsSettingsPage({super.key, required this.access});

  final NotificationAccess access;

  @override
  Widget build(BuildContext context) {
    return UiSubPageScaffold(
      topFeedbackHost: true,
      appBar: AppBar(title: const Text('通知与提醒')),
      body: ValueListenableBuilder<NotificationState>(
        valueListenable: access.state,
        builder: (context, state, _) =>
            _NotificationsBody(state: state, access: access),
      ),
    );
  }
}

class _NotificationsBody extends StatelessWidget {
  const _NotificationsBody({required this.state, required this.access});

  final NotificationState state;
  final NotificationAccess access;

  bool get _canEdit => state.supportedOnPlatform && !state.ephemeralDisabled;

  bool get _controlsEnabled => _canEdit && state.settings.enabled;

  bool get _backgroundControlsEnabled =>
      _controlsEnabled && state.capabilities.supportsBackgroundPoll;

  Future<void> _pickQuietTime(
    BuildContext context, {
    required bool isStart,
  }) async {
    final currentMinutes = isStart
        ? state.settings.dndStartMinutes
        : state.settings.dndEndMinutes;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: currentMinutes ~/ 60,
        minute: currentMinutes % 60,
      ),
      helpText: isStart ? '选择免打扰开始时间' : '选择免打扰结束时间',
    );
    if (picked == null || !context.mounted) return;
    final nextMinutes = picked.hour * 60 + picked.minute;
    final next = isStart
        ? state.settings.copyWith(dndStartMinutes: nextMinutes)
        : state.settings.copyWith(dndEndMinutes: nextMinutes);
    await access.updateSettings(next);
  }

  @override
  Widget build(BuildContext context) {
    final settings = state.settings;
    final caps = state.capabilities;
    final showPermissionBanner = _canEdit && !caps.permissionGranted;

    return ListView(
      key: const PageStorageKey<String>('notifications-settings-page'),
      padding: UbaaTheme.pageInsets(context, top: 8),
      children: [
        if (state.ephemeralDisabled)
          const _StatusBanner(
            key: ValueKey('notifications-ephemeral-banner'),
            icon: Icons.shield_outlined,
            title: '临时模式已停用通知',
            message: '当前处于纯内存临时会话模式，不落盘通知设置，也不调度本地或后台提醒。',
            tone: _BannerTone.neutral,
          )
        else if (state.capabilityProbeFailed)
          const _StatusBanner(
            key: ValueKey('notifications-probe-failed-banner'),
            icon: Icons.warning_amber_outlined,
            title: '通知能力探测失败',
            message: '暂时无法读取当前设备的系统通知能力，请检查系统设置后重新进入页面或恢复前台重试。',
            tone: _BannerTone.warning,
          )
        else if (!state.supportedOnPlatform)
          const _StatusBanner(
            key: ValueKey('notifications-unsupported-banner'),
            icon: Icons.desktop_windows_outlined,
            title: '当前平台暂不支持系统通知',
            message: '本地定时提醒与后台推送仅在移动端（Android、iOS、HarmonyOS）可用，桌面端保持静默运行。',
            tone: _BannerTone.neutral,
          ),

        if (showPermissionBanner) ...[
          _PermissionBanner(
            key: const ValueKey('notifications-permission-banner'),
            status: caps.permissionStatus,
            onRequest: () async {
              final granted = await access.requestPermission();
              if (context.mounted && !granted) {
                UbaaFeedback.show(
                  context,
                  '未获得系统通知权限，请在系统设置中开启',
                  kind: UbaaFeedbackKind.info,
                );
              }
            },
          ),
          const SizedBox(height: 12),
        ],

        if (state.errorMessage case final error?) ...[
          _StatusBanner(
            key: const ValueKey('notifications-error-banner'),
            icon: Icons.error_outline,
            title: '提醒同步遇到问题',
            message: error,
            tone: _BannerTone.warning,
          ),
          const SizedBox(height: 12),
        ],

        Card(
          child: SwitchListTile(
            key: const ValueKey('notifications-master-switch'),
            secondary: const Icon(Icons.notifications_active_outlined),
            title: const Text('开启通知与提醒'),
            subtitle: Text(_masterSubtitle(state)),
            value: settings.enabled,
            onChanged: _canEdit
                ? (value) => unawaited(access.setEnabled(value))
                : null,
          ),
        ),

        if (state.calendarFallbackActive) ...[
          const SizedBox(height: 12),
          _StatusBanner(
            key: const ValueKey('notifications-ohos-calendar-fallback-banner'),
            icon: Icons.event_available_outlined,
            title: '已启用系统日历降级提醒（CalendarKit）',
            message: state.calendarSyncEnabled
                ? '当前设备未授予后台代理提醒权限，已自动将课程、考试与日程提前提醒写入同步的系统日历事件，避免漏响。'
                : '当前设备未授予后台代理提醒权限。请在「日程 → 数据与同步」中开启单向同步到系统日历，UBAA 将自动写入事件提醒作为无缝降级方案。',
            tone: _BannerTone.info,
          ),
        ] else if (state.antiDoubleRingActive) ...[
          const SizedBox(height: 12),
          const _StatusBanner(
            key: ValueKey('notifications-anti-double-ring-banner'),
            icon: Icons.notifications_paused_outlined,
            title: '已开启系统日历防双响协调',
            message: 'UBAA 本地定时提醒生效期间，同步到系统日历的重叠事件已自动静音，避免同一事项重复响铃。',
            tone: _BannerTone.info,
          ),
        ],

        const SizedBox(height: 16),
        const UiSectionTitle('本地定时提醒'),
        Card(
          child: Column(
            children: [
              SwitchListTile(
                key: const ValueKey('notifications-schedule-exam-switch'),
                secondary: const Icon(Icons.school_outlined),
                title: const Text('课程与考试提醒'),
                subtitle: const Text('课前与考试开始前按提前量发送本地提醒'),
                value: settings.scheduleExamEnabled,
                onChanged: _controlsEnabled
                    ? (value) => unawaited(
                        access.updateSettings(
                          settings.copyWith(scheduleExamEnabled: value),
                        ),
                      )
                    : null,
              ),
              if (settings.scheduleExamEnabled)
                _LeadTimePickerRow(
                  key: const ValueKey('notifications-schedule-lead-picker'),
                  label: '提前提醒',
                  options: NotificationSettings.scheduleLeadOptions,
                  selected: settings.scheduleLeadMinutes,
                  enabled: _controlsEnabled,
                  onSelected: (minutes) => unawaited(
                    access.updateSettings(
                      settings.copyWith(scheduleLeadMinutes: minutes),
                    ),
                  ),
                ),
              const Divider(height: 1, indent: 16),
              SwitchListTile(
                key: const ValueKey('notifications-agenda-ddl-switch'),
                secondary: const Icon(Icons.checklist_outlined),
                title: const Text('日程与待办提醒'),
                subtitle: const Text('覆盖自建日程、SPOC/希冀作业、博雅、研讨室、图书馆座位与借阅'),
                value: settings.agendaDdlEnabled,
                onChanged: _controlsEnabled
                    ? (value) => unawaited(
                        access.updateSettings(
                          settings.copyWith(agendaDdlEnabled: value),
                        ),
                      )
                    : null,
              ),
              if (settings.agendaDdlEnabled)
                _LeadTimePickerRow(
                  key: const ValueKey('notifications-ddl-lead-picker'),
                  label: '提前提醒',
                  options: NotificationSettings.ddlLeadOptions,
                  selected: settings.ddlLeadMinutes,
                  enabled: _controlsEnabled,
                  onSelected: (minutes) => unawaited(
                    access.updateSettings(
                      settings.copyWith(ddlLeadMinutes: minutes),
                    ),
                  ),
                ),
              if (state.ygdkVisible) ...[
                const Divider(height: 1, indent: 16),
                SwitchListTile(
                  key: const ValueKey('notifications-ygdk-switch'),
                  secondary: const Icon(Icons.directions_run_rounded),
                  title: const Text('阳光打卡提醒'),
                  subtitle: const Text('与首页和阳光打卡页共用同一开关，切换即时同步'),
                  value: state.ygdkReminder.enabled,
                  onChanged: !state.ephemeralDisabled
                      ? (value) =>
                            unawaited(access.setYgdkReminderEnabled(value))
                      : null,
                ),
              ],
            ],
          ),
        ),

        const SizedBox(height: 16),
        const UiSectionTitle('隐私与免打扰'),
        Card(
          child: Column(
            children: [
              SwitchListTile(
                key: const ValueKey('notifications-lock-screen-privacy-switch'),
                secondary: const Icon(Icons.lock_outline),
                title: const Text('锁屏隐藏详情'),
                subtitle: const Text('锁屏时仅显示通用提醒标题，隐藏课程名、地点、邮件主题与电量等详情'),
                value: settings.hideDetailsOnLockScreen,
                onChanged: _controlsEnabled
                    ? (value) => unawaited(
                        access.updateSettings(
                          settings.copyWith(hideDetailsOnLockScreen: value),
                        ),
                      )
                    : null,
              ),
              const Divider(height: 1, indent: 16),
              SwitchListTile(
                key: const ValueKey('notifications-dnd-switch'),
                secondary: const Icon(Icons.bedtime_outlined),
                title: const Text('夜间免打扰'),
                subtitle: Text(
                  '时段 ${formatNotificationMinutesOfDay(settings.dndStartMinutes)}–'
                  '${formatNotificationMinutesOfDay(settings.dndEndMinutes)} · '
                  '仅暂停后台邮件与校园动态推送，绝不静音课程、考试和日程 DDL 等本地定时提醒',
                ),
                value: settings.dndEnabled,
                onChanged: _controlsEnabled
                    ? (value) => unawaited(
                        access.updateSettings(
                          settings.copyWith(dndEnabled: value),
                        ),
                      )
                    : null,
              ),
              if (settings.dndEnabled)
                Padding(
                  padding: const EdgeInsets.fromLTRB(56, 0, 16, 12),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ActionChip(
                        key: const ValueKey('notifications-dnd-start-chip'),
                        avatar: const Icon(Icons.schedule, size: 16),
                        label: Text(
                          '开始 ${formatNotificationMinutesOfDay(settings.dndStartMinutes)}',
                        ),
                        onPressed: _controlsEnabled
                            ? () => unawaited(
                                _pickQuietTime(context, isStart: true),
                              )
                            : null,
                      ),
                      ActionChip(
                        key: const ValueKey('notifications-dnd-end-chip'),
                        avatar: const Icon(Icons.wb_sunny_outlined, size: 16),
                        label: Text(
                          '结束 ${formatNotificationMinutesOfDay(settings.dndEndMinutes)}',
                        ),
                        onPressed: _controlsEnabled
                            ? () => unawaited(
                                _pickQuietTime(context, isStart: false),
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),

        const SizedBox(height: 16),
        const UiSectionTitle('后台动态推送'),
        if (caps.supportsBackgroundPoll &&
            defaultTargetPlatform.name == 'ohos') ...[
          const _StatusBanner(
            key: ValueKey('notifications-ohos-delay-banner'),
            icon: Icons.schedule_outlined,
            title: '动态推送可能延迟',
            message:
                '鸿蒙系统根据省电策略和应用使用频率安排后台任务。'
                '检查间隔为活跃应用 ≥2 小时、常用 ≥4 小时、普通 ≥24 小时。',
            tone: _BannerTone.info,
          ),
          const SizedBox(height: 12),
        ],
        if (_canEdit && !caps.supportsBackgroundPoll) ...[
          const _StatusBanner(
            key: ValueKey('notifications-background-upcoming-banner'),
            icon: Icons.schedule_send_outlined,
            title: '后台动态推送即将支持',
            message: '当前版本已启用本地定时提醒；邮箱新邮件、宿舍低电量及成绩/作业后台静默轮询将在后续原生通道开放后自动解锁。',
            tone: _BannerTone.neutral,
          ),
          const SizedBox(height: 12),
        ],
        Card(
          child: Column(
            children: [
              SwitchListTile(
                key: const ValueKey('notifications-mail-switch'),
                secondary: const Icon(Icons.mail_outline),
                title: const Text('校园邮箱新邮件'),
                subtitle: Text(
                  caps.supportsBackgroundPoll
                      ? '后台直连校园邮箱检查新邮件，无需触发校园 SSO 登录'
                      : '即将支持 · 后台直连校园邮箱检查新邮件，无需触发校园 SSO 登录',
                ),
                value: settings.mailEnabled,
                onChanged: _backgroundControlsEnabled
                    ? (value) => unawaited(
                        access.updateSettings(
                          settings.copyWith(mailEnabled: value),
                        ),
                      )
                    : null,
              ),
              const Divider(height: 1, indent: 16),
              SwitchListTile(
                key: const ValueKey('notifications-dormitory-switch'),
                secondary: const Icon(Icons.bolt_outlined),
                title: const Text('宿舍低电量提醒'),
                subtitle: Text(
                  caps.supportsBackgroundPoll
                      ? '剩余电量低于 ${settings.dormitoryLowThreshold.toStringAsFixed(0)} 度时提醒一次，无需校园 SSO'
                      : '即将支持 · 剩余电量低于 ${settings.dormitoryLowThreshold.toStringAsFixed(0)} 度时提醒一次，无需校园 SSO',
                ),
                value: settings.dormitoryEnabled,
                onChanged: _backgroundControlsEnabled
                    ? (value) => unawaited(
                        access.updateSettings(
                          settings.copyWith(dormitoryEnabled: value),
                        ),
                      )
                    : null,
              ),
              if (settings.dormitoryEnabled)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Row(
                    children: [
                      const SizedBox(width: 40),
                      Expanded(
                        child: SegmentedButton<double>(
                          showSelectedIcon: false,
                          segments: [
                            for (final kwh
                                in NotificationSettings
                                    .dormitoryThresholdOptions)
                              ButtonSegment<double>(
                                value: kwh,
                                label: Text('${kwh.toInt()}度'),
                              ),
                          ],
                          selected: {settings.dormitoryLowThreshold},
                          onSelectionChanged: _backgroundControlsEnabled
                              ? (values) => unawaited(
                                  access.updateSettings(
                                    settings.copyWith(
                                      dormitoryLowThreshold: values.single,
                                    ),
                                  ),
                                )
                              : null,
                        ),
                      ),
                    ],
                  ),
                ),
              const Divider(height: 1, indent: 16),
              SwitchListTile(
                key: const ValueKey('notifications-sso-updates-switch'),
                secondary: const Icon(Icons.grade_outlined),
                title: const Text('新出成绩与作业动态'),
                subtitle: Text(
                  !caps.supportsBackgroundPoll
                      ? '即将支持 · 默认关闭。开启后将使用本机已保存的学校账号凭据，以普通 SSO 在后台静默刷新成绩与 SPOC/希冀作业动态'
                      : settings.ssoUpdatesEnabled &&
                            state.ssoCredentialInvalidated
                      ? defaultTargetPlatform.name == 'ohos'
                            ? '凭据已失效，重新登录后恢复。默认关闭。开启后将使用本机已保存的学校账号凭据，以普通 SSO 在后台静默刷新成绩与 SPOC/希冀作业动态；鸿蒙后台不启用验证码识别，遇验证码时将暂停直至回到前台登录'
                            : '凭据已失效，重新登录后恢复。默认关闭。开启后将使用本机已保存的学校账号凭据，以普通 SSO 在后台静默刷新成绩与 SPOC/希冀作业动态'
                      : defaultTargetPlatform.name == 'ohos'
                      ? '默认关闭。开启后将使用本机已保存的学校账号凭据，以普通 SSO 在后台静默刷新成绩与 SPOC/希冀作业动态；鸿蒙后台不启用验证码识别，遇验证码时将暂停直至回到前台登录'
                      : '默认关闭。开启后将使用本机已保存的学校账号凭据，以普通 SSO 在后台静默刷新成绩与 SPOC/希冀作业动态',
                ),
                value: settings.ssoUpdatesEnabled,
                onChanged: _backgroundControlsEnabled
                    ? (value) => unawaited(
                        access.updateSettings(
                          settings.copyWith(ssoUpdatesEnabled: value),
                        ),
                      )
                    : null,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }

  static String _masterSubtitle(NotificationState state) {
    if (state.ephemeralDisabled) return '纯内存临时模式下不可用';
    if (state.capabilityProbeFailed) return '通知能力探测失败，请稍后重试';
    if (!state.supportedOnPlatform) return '当前桌面平台暂不支持';
    if (!state.settings.enabled) return '开启后可接收课前、考试、待办截止与后台校园提醒';
    if (state.syncing) return '正在同步本地定时提醒…';
    if (state.calendarFallbackActive) return '已开启（本地定时将通过系统日历降级提醒）';
    if (state.scheduledCount > 0) {
      return '已排期未来 ${state.scheduledCount} 条本地定时提醒';
    }
    return '已开启，随课表与日程更新自动刷新排期';
  }
}

class _LeadTimePickerRow extends StatelessWidget {
  const _LeadTimePickerRow({
    super.key,
    required this.label,
    required this.options,
    required this.selected,
    required this.enabled,
    required this.onSelected,
  });

  final String label;
  final List<int> options;
  final int selected;
  final bool enabled;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(56, 0, 16, 12),
      child: Row(
        children: [
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                for (final minutes in options)
                  ButtonSegment<int>(
                    value: minutes,
                    label: Text('$minutes 分钟'),
                  ),
              ],
              selected: {selected},
              onSelectionChanged: enabled
                  ? (values) => onSelected(values.single)
                  : null,
            ),
          ),
        ],
      ),
    );
  }
}

class _PermissionBanner extends StatelessWidget {
  const _PermissionBanner({
    super.key,
    required this.status,
    required this.onRequest,
  });

  final NotificationPermissionStatus status;
  final Future<void> Function() onRequest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final denied = status == NotificationPermissionStatus.denied;
    return Card(
      color: colors.secondaryContainer.withValues(alpha: 0.65),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              denied
                  ? Icons.notifications_off_outlined
                  : Icons.notifications_none_outlined,
              color: colors.onSecondaryContainer,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    denied ? '系统通知权限未开启' : '尚未授予系统通知权限',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.onSecondaryContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    denied
                        ? '请授予通知权限或在系统设置中允许 UBAA 发送通知，否则定时提醒将无法送达。'
                        : '开启通知前需要向系统申请通知权限。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSecondaryContainer,
                    ),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    key: const ValueKey('notifications-request-permission-btn'),
                    onPressed: () => unawaited(onRequest()),
                    icon: const Icon(Icons.check_circle_outline, size: 18),
                    label: const Text('请求通知权限'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _BannerTone { info, warning, neutral }

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    required this.tone,
  });

  final IconData icon;
  final String title;
  final String message;
  final _BannerTone tone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (bg, fg) = switch (tone) {
      _BannerTone.info => (
        colors.primaryContainer.withValues(alpha: 0.45),
        colors.onPrimaryContainer,
      ),
      _BannerTone.warning => (
        colors.errorContainer.withValues(alpha: 0.55),
        colors.onErrorContainer,
      ),
      _BannerTone.neutral => (
        colors.surfaceContainerHighest.withValues(alpha: 0.65),
        colors.onSurfaceVariant,
      ),
    };
    return Card(
      color: bg,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 20, color: fg),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    message,
                    style: theme.textTheme.bodySmall?.copyWith(color: fg),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
