import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../common/section.dart';
import '../features/agenda/format.dart' show SystemCalendarSyncAccess;
import '../shared/feedback.dart';
import '../shared/layout/sub_page_scaffold.dart';
import '../theme.dart';
import 'mail_muted_senders_dialog.dart';

/// 通知与提醒设置页（定时提醒、动态推送偏好与发件人免打扰）。
class NotificationsSettingsPage extends StatelessWidget {
  const NotificationsSettingsPage({
    super.key,
    required this.access,
    this.systemCalendar,
    this.onOpenSystemCalendar,
  });

  final NotificationAccess access;
  final SystemCalendarSyncAccess? systemCalendar;
  final VoidCallback? onOpenSystemCalendar;

  @override
  Widget build(BuildContext context) {
    final listenable = systemCalendar == null
        ? access.state
        : Listenable.merge([access.state, systemCalendar!.state]);
    return UiSubPageScaffold(
      topFeedbackHost: true,
      appBar: AppBar(title: const Text('通知与提醒')),
      body: ListenableBuilder(
        listenable: listenable,
        builder: (context, _) => _NotificationsBody(
          state: access.state.value,
          calendarState: systemCalendar?.state.value,
          access: access,
          onOpenSystemCalendar: onOpenSystemCalendar,
        ),
      ),
    );
  }
}

class _NotificationsBody extends StatelessWidget {
  const _NotificationsBody({
    required this.state,
    this.calendarState,
    required this.access,
    this.onOpenSystemCalendar,
  });

  final NotificationState state;
  final SystemCalendarSyncState? calendarState;
  final NotificationAccess access;
  final VoidCallback? onOpenSystemCalendar;

  bool get _canEdit => state.supportedOnPlatform && !state.ephemeralDisabled;

  bool get _controlsEnabled => _canEdit && state.enabled;

  bool get _backgroundControlsEnabled =>
      _controlsEnabled && state.capabilities.supportsBackgroundPoll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final settings = state.settings;
    final caps = state.capabilities;
    final showPermissionBanner = _canEdit && !caps.permissionGranted;
    final isOhos = defaultTargetPlatform.name == 'ohos';
    final calReady = _isCalendarFallbackReady(state, calendarState);
    final calPermissionDenied = _isCalendarPermissionDenied(calendarState);
    final calEnabled =
        calendarState?.settings.enabled ?? state.calendarSyncEnabled;

    return ListView(
      key: const PageStorageKey<String>('notifications-settings-page'),
      padding: UbaaTheme.pageInsets(context, top: 8),
      children: [
        if (state.ephemeralDisabled)
          const _StatusBanner(
            key: ValueKey('notifications-ephemeral-banner'),
            icon: Icons.shield_outlined,
            title: '临时模式已停用通知',
            message: '临时会话不保存通知设置，也不会发送提醒。',
            tone: _BannerTone.neutral,
          )
        else if (state.capabilityProbeFailed)
          const _StatusBanner(
            key: ValueKey('notifications-probe-failed-banner'),
            icon: Icons.warning_amber_outlined,
            title: '无法读取通知状态',
            message: '暂时无法获取系统通知能力，请稍后重试。',
            tone: _BannerTone.warning,
          )
        else if (!state.supportedOnPlatform)
          const _StatusBanner(
            key: ValueKey('notifications-unsupported-banner'),
            icon: Icons.desktop_windows_outlined,
            title: '当前平台不支持系统通知',
            message: '通知与提醒仅在移动端可用。',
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
            title: '提醒同步失败',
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
            subtitle: Text(_masterSubtitle(state, calendarState)),
            value: state.enabled,
            onChanged: _canEdit
                ? (value) => unawaited(access.setEnabled(value))
                : null,
          ),
        ),

        if (state.calendarFallbackActive) ...[
          const SizedBox(height: 12),
          _StatusBanner(
            key: const ValueKey('notifications-ohos-calendar-fallback-banner'),
            icon: calReady
                ? Icons.event_available_outlined
                : Icons.event_busy_outlined,
            title: calReady ? '已改用系统日历提醒' : '需开启系统日历同步以接收定时提醒',
            message: calReady
                ? '当前设备无法直接发送定时提醒，已将提前提醒写入系统日历。'
                : '当前系统不支持后台代理提醒，开启系统日历同步后将通过日历触发课前与待办提醒。',
            tone: calReady ? _BannerTone.info : _BannerTone.warning,
            action: onOpenSystemCalendar == null
                ? null
                : TextButton(
                    key: const ValueKey('notifications-fallback-open-calendar'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 32),
                    ),
                    onPressed: onOpenSystemCalendar,
                    child: Text(calReady ? '前往系统日历同步' : '开启系统日历同步'),
                  ),
          ),
        ],

        const SizedBox(height: 16),
        const UiSectionTitle('定时提醒'),
        Card(
          child: Column(
            children: [
              SwitchListTile(
                key: const ValueKey('notifications-schedule-exam-switch'),
                secondary: const Icon(Icons.school_outlined),
                title: const Text('课程与考试'),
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
                _LeadTimeSliderRow(
                  key: const ValueKey('notifications-schedule-lead-slider'),
                  value: settings.scheduleLeadMinutes,
                  enabled: _controlsEnabled,
                  onChanged: (minutes) => unawaited(
                    access.updateSettings(
                      settings.copyWith(scheduleLeadMinutes: minutes),
                    ),
                  ),
                ),
              const Divider(height: 1, indent: 16),
              SwitchListTile(
                key: const ValueKey('notifications-agenda-ddl-switch'),
                secondary: const Icon(Icons.checklist_outlined),
                title: const Text('日程与待办'),
                subtitle: const Text('作业、博雅、预约与自建日程'),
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
                _LeadTimeSliderRow(
                  key: const ValueKey('notifications-ddl-lead-slider'),
                  value: settings.ddlLeadMinutes,
                  enabled: _controlsEnabled,
                  onChanged: (minutes) => unawaited(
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
                  title: const Text('阳光打卡'),
                  subtitle: const Text('未达标时提醒'),
                  value: state.ygdkReminder.enabled,
                  onChanged: !state.ephemeralDisabled
                      ? (value) =>
                            unawaited(access.setYgdkReminderEnabled(value))
                      : null,
                ),
              ],
              if (onOpenSystemCalendar case final openCalendar?) ...[
                const Divider(height: 1, indent: 16),
                ListTile(
                  key: const ValueKey('notifications-open-system-calendar'),
                  dense: true,
                  leading: const Icon(Icons.event_note_outlined),
                  title: const Text('系统日历同步'),
                  subtitle: Text(
                    state.antiDoubleRingActive
                        ? '已开启 · 已自动静音重叠提醒'
                        : state.calendarFallbackActive && calReady
                        ? '已作为提醒通道'
                        : state.calendarFallbackActive && calPermissionDenied
                        ? '日历权限未开启'
                        : calEnabled
                        ? '已开启 · 单向写入「UBAA 日程」'
                        : '单向写入「UBAA 日程」',
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: openCalendar,
                ),
              ],
            ],
          ),
        ),

        const SizedBox(height: 16),
        const UiSectionTitle('动态推送'),
        if (_canEdit && !caps.supportsBackgroundPoll) ...[
          const _StatusBanner(
            key: ValueKey('notifications-background-upcoming-banner'),
            icon: Icons.schedule_send_outlined,
            title: '暂不支持后台推送',
            message: '新邮件、低电量与成绩作业动态将在后续版本开放。',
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
                value: settings.mailEnabled,
                onChanged: _backgroundControlsEnabled
                    ? (value) => unawaited(
                        access.updateSettings(
                          settings.copyWith(mailEnabled: value),
                        ),
                      )
                    : null,
              ),
              if (settings.mailEnabled && caps.supportsBackgroundPoll)
                Padding(
                  padding: const EdgeInsets.only(left: 40),
                  child: ListTile(
                    key: const ValueKey('notifications-mail-muted-senders'),
                    dense: true,
                    title: const Text('发件人免打扰'),
                    subtitle: Text(
                      state.mailMutedSenders.isEmpty
                          ? '未设置'
                          : '已屏蔽 ${state.mailMutedSenders.length} 个',
                    ),
                    trailing: const Icon(Icons.chevron_right, size: 20),
                    enabled: _backgroundControlsEnabled,
                    onTap: _backgroundControlsEnabled
                        ? () => unawaited(
                            showMailMutedSendersDialog(context, access: access),
                          )
                        : null,
                  ),
                ),
              const Divider(height: 1, indent: 16),
              SwitchListTile(
                key: const ValueKey('notifications-dormitory-switch'),
                secondary: const Icon(Icons.bolt_outlined),
                title: const Text('宿舍低电量'),
                subtitle:
                    !caps.supportsBackgroundPoll || settings.dormitoryEnabled
                    ? null
                    : Text(
                        '低于 ${settings.dormitoryLowThreshold.toStringAsFixed(0)} 度时提醒',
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
                  padding: const EdgeInsets.fromLTRB(56, 0, 16, 12),
                  child: SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<double>(
                      showSelectedIcon: false,
                      segments: [
                        for (final kwh
                            in NotificationSettings.dormitoryThresholdOptions)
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
                ),
              const Divider(height: 1, indent: 16),
              SwitchListTile(
                key: const ValueKey('notifications-sso-updates-switch'),
                secondary: const Icon(Icons.grade_outlined),
                title: const Text('成绩与作业动态'),
                subtitle: !caps.supportsBackgroundPoll
                    ? null
                    : settings.ssoUpdatesEnabled &&
                          state.ssoCredentialInvalidated
                    ? Text(
                        '登录凭据已失效，重新登录后恢复',
                        style: TextStyle(color: colors.error),
                      )
                    : const Text('新出成绩与作业更新'),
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
        if (caps.supportsBackgroundPoll)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              isOhos
                  ? '受系统省电策略限制，动态推送可能延迟；成绩与作业使用本机凭据静默刷新。'
                  : '后台定期检查，成绩与作业使用本机凭据静默刷新。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant.withValues(alpha: 0.78),
              ),
            ),
          ),
        const SizedBox(height: 12),
      ],
    );
  }

  static bool _isCalendarPermissionDenied(
    SystemCalendarSyncState? calendarState,
  ) => calendarState?.phase == SystemCalendarSyncPhase.permissionDenied;

  static bool _isCalendarFallbackReady(
    NotificationState state,
    SystemCalendarSyncState? calendarState,
  ) {
    if (calendarState == null) return state.calendarSyncEnabled;
    return calendarState.settings.enabled &&
        calendarState.phase != SystemCalendarSyncPhase.permissionDenied &&
        calendarState.phase != SystemCalendarSyncPhase.error &&
        calendarState.errorMessage == null;
  }

  static String _masterSubtitle(
    NotificationState state,
    SystemCalendarSyncState? calendarState,
  ) {
    if (state.ephemeralDisabled) return '临时模式下不可用';
    if (state.capabilityProbeFailed) return '无法读取通知状态';
    if (!state.supportedOnPlatform) return '仅移动端支持';
    if (!state.enabled) return '已关闭';
    if (state.syncing) return '正在同步提醒…';
    if (state.calendarFallbackActive) {
      if (_isCalendarFallbackReady(state, calendarState)) {
        return '已开启 · 系统日历提醒';
      }
      return _isCalendarPermissionDenied(calendarState)
          ? '日历权限未开启'
          : '需开启系统日历同步';
    }
    if (!state.capabilities.permissionGranted) return '未开启系统通知权限';
    if (state.scheduledCount > 0) {
      return '已排期 ${state.scheduledCount} 条提醒';
    }
    return '已开启';
  }
}

class _LeadTimeSliderRow extends StatefulWidget {
  const _LeadTimeSliderRow({
    super.key,
    required this.value,
    required this.enabled,
    required this.onChanged,
  });

  final int value;
  final bool enabled;
  final ValueChanged<int> onChanged;

  @override
  State<_LeadTimeSliderRow> createState() => _LeadTimeSliderRowState();
}

class _LeadTimeSliderRowState extends State<_LeadTimeSliderRow> {
  int? _draftMinutes;
  int? _pendingMinutes;

  int get _displayMinutes =>
      (_draftMinutes ?? _pendingMinutes ?? widget.value).clamp(
        NotificationSettings.minLeadMinutes,
        NotificationSettings.maxLeadMinutes,
      );

  @override
  void didUpdateWidget(covariant _LeadTimeSliderRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && oldWidget.enabled) {
      _draftMinutes = null;
      _pendingMinutes = null;
    } else if (widget.value != oldWidget.value ||
        widget.value == _pendingMinutes) {
      _pendingMinutes = null;
    }
  }

  int _normalize(double raw) => raw.round().clamp(
    NotificationSettings.minLeadMinutes,
    NotificationSettings.maxLeadMinutes,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final displayMinutes = _displayMinutes;
    final scaleStyle = theme.textTheme.labelSmall?.copyWith(
      color: colors.onSurfaceVariant.withValues(alpha: 0.65),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(56, 0, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '提前提醒',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: widget.enabled
                      ? colors.primaryContainer
                      : colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '$displayMinutes 分钟',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: widget.enabled
                        ? colors.onPrimaryContainer
                        : colors.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              tickMarkShape: SliderTickMarkShape.noTickMark,
              showValueIndicator: ShowValueIndicator.never,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: Slider(
              min: NotificationSettings.minLeadMinutes.toDouble(),
              max: NotificationSettings.maxLeadMinutes.toDouble(),
              divisions:
                  NotificationSettings.maxLeadMinutes -
                  NotificationSettings.minLeadMinutes,
              padding: EdgeInsets.zero,
              value: displayMinutes.toDouble(),
              onChanged: widget.enabled
                  ? (raw) {
                      final next = _normalize(raw);
                      if (next != _draftMinutes) {
                        setState(() => _draftMinutes = next);
                      }
                    }
                  : null,
              onChangeEnd: widget.enabled
                  ? (raw) {
                      final committed = _normalize(raw);
                      setState(() {
                        _draftMinutes = null;
                        _pendingMinutes = committed == widget.value
                            ? null
                            : committed;
                      });
                      if (committed != widget.value) {
                        widget.onChanged(committed);
                      }
                    }
                  : null,
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${NotificationSettings.minLeadMinutes} 分钟',
                style: scaleStyle,
              ),
              Text(
                '${NotificationSettings.maxLeadMinutes} 分钟',
                style: scaleStyle,
              ),
            ],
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
                    denied ? '系统通知权限未开启' : '尚未授予通知权限',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.onSecondaryContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    denied ? '请在系统设置中允许通知，否则提醒无法送达。' : '授权后即可接收课程、待办与校园动态提醒。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSecondaryContainer,
                    ),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    key: const ValueKey('notifications-request-permission-btn'),
                    onPressed: () => unawaited(onRequest()),
                    icon: const Icon(Icons.check_circle_outline, size: 18),
                    label: const Text('开启通知权限'),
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
    this.action,
  });

  final IconData icon;
  final String title;
  final String message;
  final _BannerTone tone;
  final Widget? action;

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
                  if (action case final button?) ...[
                    const SizedBox(height: 6),
                    button,
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
