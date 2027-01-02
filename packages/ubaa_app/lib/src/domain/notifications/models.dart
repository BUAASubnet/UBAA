/// 跨端统一通知领域模型、渠道枚举、设置持久化与防双响规则。
library;

import 'package:flutter/foundation.dart' show ValueListenable;

import '../feature/home.dart' show YgdkReminderSettings;
import '../agenda/system_calendar.dart' show SystemCalendarReminderPolicy;

/// 通知渠道标识（与 Android NotificationChannel / iOS / OHOS 原生契约严格一致）。
enum NotificationChannelId {
  scheduleExam('schedule_exam', '课程与考试提醒'),
  agendaDdl('agenda_ddl', '日程与待办提醒'),
  mail('mail', '校园邮箱新邮件'),
  campusUpdates('campus_updates', '校园动态与低电量');

  const NotificationChannelId(this.wireName, this.label);

  final String wireName;
  final String label;

  static NotificationChannelId? fromWireName(String? raw) {
    for (final item in values) {
      if (item.wireName == raw) return item;
    }
    return null;
  }
}

/// 系统通知权限状态（与 `cn.edu.buaa.ubaa/notifications` 通道契约一致）。
enum NotificationPermissionStatus {
  granted('granted'),
  denied('denied'),
  notDetermined('notDetermined'),
  unsupported('unsupported');

  const NotificationPermissionStatus(this.wireName);

  final String wireName;

  static NotificationPermissionStatus fromWireName(String? raw) {
    for (final item in values) {
      if (item.wireName == raw) return item;
    }
    return NotificationPermissionStatus.unsupported;
  }
}

/// 平台通知能力快照（由原生 `getCapabilities` 实时探测返回）。
final class NotificationCapabilities {
  const NotificationCapabilities({
    required this.supported,
    required this.permissionStatus,
    required this.canScheduleLocal,
    required this.supportsAgentReminder,
    required this.supportsBackgroundPoll,
  });

  static const unsupported = NotificationCapabilities(
    supported: false,
    permissionStatus: NotificationPermissionStatus.unsupported,
    canScheduleLocal: false,
    supportsAgentReminder: false,
    supportsBackgroundPoll: false,
  );

  final bool supported;
  final NotificationPermissionStatus permissionStatus;
  final bool canScheduleLocal;
  final bool supportsAgentReminder;
  final bool supportsBackgroundPoll;

  bool get permissionGranted =>
      permissionStatus == NotificationPermissionStatus.granted;

  /// 原生本地定时提醒处于可用状态（Android/iOS 获权限后为 true；OHOS 还需具备代理提醒 ACL）。
  bool get nativeLocalSchedulingActive =>
      supported &&
      canScheduleLocal &&
      supportsAgentReminder &&
      permissionGranted;

  /// 是否处于 OHOS 无代理提醒 ACL 场景，需要自动降级到系统日历提醒。
  bool get needsCalendarKitFallback => supported && !supportsAgentReminder;
  bool get calendarFallbackActive =>
      needsCalendarKitFallback && permissionGranted;

  factory NotificationCapabilities.fromMap(Map<Object?, Object?>? raw) {
    if (raw == null) return unsupported;
    return NotificationCapabilities(
      supported: raw['supported'] == true,
      permissionStatus: NotificationPermissionStatus.fromWireName(
        raw['permissionStatus']?.toString(),
      ),
      canScheduleLocal: raw['canScheduleLocal'] == true,
      supportsAgentReminder: raw['supportsAgentReminder'] == true,
      supportsBackgroundPoll: raw['supportsBackgroundPoll'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is NotificationCapabilities &&
      other.supported == supported &&
      other.permissionStatus == permissionStatus &&
      other.canScheduleLocal == canScheduleLocal &&
      other.supportsAgentReminder == supportsAgentReminder &&
      other.supportsBackgroundPoll == supportsBackgroundPoll;

  @override
  int get hashCode => Object.hash(
    supported,
    permissionStatus,
    canScheduleLocal,
    supportsAgentReminder,
    supportsBackgroundPoll,
  );
}

/// 每账号持久化于 `user.sqlite` `LocalOnly` 域的设备级通知偏好（绝不写入 SharedPreferences，也不跨设备云同步）。
final class NotificationSettings {
  const NotificationSettings({
    this.enabled = true,
    this.scheduleExamEnabled = true,
    this.scheduleLeadMinutes = defaultScheduleLeadMinutes,
    this.agendaDdlEnabled = true,
    this.ddlLeadMinutes = defaultDdlLeadMinutes,
    this.mailEnabled = true,
    this.dormitoryEnabled = true,
    this.dormitoryLowThreshold = defaultDormitoryLowThreshold,
    this.ssoUpdatesEnabled = true,
  });

  static const defaultScheduleLeadMinutes = 15;
  static const defaultDdlLeadMinutes = 30;
  static const defaultDormitoryLowThreshold = 20.0;

  static const minLeadMinutes = 5;
  static const maxLeadMinutes = 60;
  static const dormitoryThresholdOptions = <double>[10.0, 20.0, 30.0, 50.0];

  final bool enabled;
  final bool scheduleExamEnabled;
  final int scheduleLeadMinutes;
  final bool agendaDdlEnabled;
  final int ddlLeadMinutes;
  final bool mailEnabled;
  final bool dormitoryEnabled;
  final double dormitoryLowThreshold;
  final bool ssoUpdatesEnabled;

  NotificationSettings copyWith({
    bool? enabled,
    bool? scheduleExamEnabled,
    int? scheduleLeadMinutes,
    bool? agendaDdlEnabled,
    int? ddlLeadMinutes,
    bool? mailEnabled,
    bool? dormitoryEnabled,
    double? dormitoryLowThreshold,
    bool? ssoUpdatesEnabled,
  }) => NotificationSettings(
    enabled: enabled ?? this.enabled,
    scheduleExamEnabled: scheduleExamEnabled ?? this.scheduleExamEnabled,
    scheduleLeadMinutes: scheduleLeadMinutes ?? this.scheduleLeadMinutes,
    agendaDdlEnabled: agendaDdlEnabled ?? this.agendaDdlEnabled,
    ddlLeadMinutes: ddlLeadMinutes ?? this.ddlLeadMinutes,
    mailEnabled: mailEnabled ?? this.mailEnabled,
    dormitoryEnabled: dormitoryEnabled ?? this.dormitoryEnabled,
    dormitoryLowThreshold: dormitoryLowThreshold ?? this.dormitoryLowThreshold,
    ssoUpdatesEnabled: ssoUpdatesEnabled ?? this.ssoUpdatesEnabled,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'scheduleExamEnabled': scheduleExamEnabled,
    'scheduleLeadMinutes': scheduleLeadMinutes,
    'agendaDdlEnabled': agendaDdlEnabled,
    'ddlLeadMinutes': ddlLeadMinutes,
    'mailEnabled': mailEnabled,
    'dormitoryEnabled': dormitoryEnabled,
    'dormitoryLowThreshold': dormitoryLowThreshold,
    'ssoUpdatesEnabled': ssoUpdatesEnabled,
  };

  factory NotificationSettings.fromJson(Object? raw) {
    if (raw is! Map) return const NotificationSettings();
    bool flag(String key, bool fallback) =>
        raw[key] is bool ? raw[key] as bool : fallback;
    int lead(String key, int fallback) {
      final v = raw[key];
      return v is int && v >= minLeadMinutes && v <= maxLeadMinutes
          ? v
          : fallback;
    }

    double threshold(String key, double fallback) {
      final v = raw[key];
      if (v is num && v.isFinite && v > 0 && v <= 500) return v.toDouble();
      return fallback;
    }

    return NotificationSettings(
      enabled: flag('enabled', true),
      scheduleExamEnabled: flag('scheduleExamEnabled', true),
      scheduleLeadMinutes: lead(
        'scheduleLeadMinutes',
        defaultScheduleLeadMinutes,
      ),
      agendaDdlEnabled: flag('agendaDdlEnabled', true),
      ddlLeadMinutes: lead('ddlLeadMinutes', defaultDdlLeadMinutes),
      mailEnabled: flag('mailEnabled', true),
      dormitoryEnabled: flag('dormitoryEnabled', true),
      dormitoryLowThreshold: threshold(
        'dormitoryLowThreshold',
        defaultDormitoryLowThreshold,
      ),
      ssoUpdatesEnabled: flag('ssoUpdatesEnabled', true),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is NotificationSettings &&
      other.enabled == enabled &&
      other.scheduleExamEnabled == scheduleExamEnabled &&
      other.scheduleLeadMinutes == scheduleLeadMinutes &&
      other.agendaDdlEnabled == agendaDdlEnabled &&
      other.ddlLeadMinutes == ddlLeadMinutes &&
      other.mailEnabled == mailEnabled &&
      other.dormitoryEnabled == dormitoryEnabled &&
      other.dormitoryLowThreshold == dormitoryLowThreshold &&
      other.ssoUpdatesEnabled == ssoUpdatesEnabled;

  @override
  int get hashCode => Object.hash(
    enabled,
    scheduleExamEnabled,
    scheduleLeadMinutes,
    agendaDdlEnabled,
    ddlLeadMinutes,
    mailEnabled,
    dormitoryEnabled,
    dormitoryLowThreshold,
    ssoUpdatesEnabled,
  );
}

/// 根据当前通知开关与平台能力计算系统日历事件的提醒策略：
/// - UBAA 本地通知已激活时返回 `none`（防双响）；
/// - OHOS 无代理提醒 ACL 且开启本地提醒时，自动把提前量写入系统日历事件作为 CalendarKit 降级。
SystemCalendarReminderPolicy computeSystemCalendarReminderPolicy({
  required NotificationSettings settings,
  required NotificationCapabilities capabilities,
}) {
  if (!settings.enabled) return SystemCalendarReminderPolicy.none;
  if (capabilities.nativeLocalSchedulingActive) {
    return SystemCalendarReminderPolicy.none;
  }
  if (capabilities.calendarFallbackActive) {
    return SystemCalendarReminderPolicy(
      scheduleExamMinutes: settings.scheduleExamEnabled
          ? settings.scheduleLeadMinutes
          : null,
      agendaDdlMinutes: settings.agendaDdlEnabled
          ? settings.ddlLeadMinutes
          : null,
    );
  }
  return SystemCalendarReminderPolicy.none;
}

/// 提交给原生 `syncLocalReminders` 的规范化本地提醒载荷。
final class LocalReminderPayload {
  const LocalReminderPayload({
    required this.id,
    required this.channel,
    required this.title,
    required this.body,
    required this.fireAtMs,
    required this.deepLink,
  });

  final String id;
  final NotificationChannelId channel;
  final String title;
  final String body;
  final int fireAtMs;
  final String deepLink;

  Map<String, Object?> toWireMap() => {
    'id': id,
    'channel': channel.wireName,
    'title': title,
    'body': body,
    'fireAtMs': fireAtMs,
    'deepLink': deepLink,
  };

  @override
  bool operator ==(Object other) =>
      other is LocalReminderPayload &&
      other.id == id &&
      other.channel == channel &&
      other.title == title &&
      other.body == body &&
      other.fireAtMs == fireAtMs &&
      other.deepLink == deepLink;

  @override
  int get hashCode => Object.hash(id, channel, title, body, fireAtMs, deepLink);
}

final _mutedSenderLocalPattern = RegExp(
  r"^[a-z0-9!#$%&'*+\-/=?^_`{|}~]+(?:\.[a-z0-9!#$%&'*+\-/=?^_`{|}~]+)*$",
);
final _mutedSenderDomainLabelPattern = RegExp(
  r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$',
);

/// 接受纯地址或邮件头中的「姓名 <地址>」，不限发件人域名。
String? normalizeMutedSenderAddress(String raw) {
  final input = raw.trim();
  final match = RegExp(r'^[^<>]*<([^<>]+)>$').firstMatch(input);
  final address = (match?[1] ?? input).trim().toLowerCase();
  if (address.isEmpty || address.length > 254) {
    return null;
  }
  final parts = address.split('@');
  if (parts.length != 2) return null;
  final local = parts[0];
  final domain = parts[1];
  if (local.isEmpty ||
      local.length > 64 ||
      !_mutedSenderLocalPattern.hasMatch(local)) {
    return null;
  }
  if (domain.isEmpty || domain.startsWith('.') || domain.endsWith('.')) {
    return null;
  }
  final labels = domain.split('.');
  if (labels.any((label) => !_mutedSenderDomainLabelPattern.hasMatch(label))) {
    return null;
  }
  return address;
}

List<String> normalizeMailMutedSenders(Iterable<Object?> raw) {
  final addresses = <String>{};
  for (final item in raw.whereType<String>()) {
    final address = normalizeMutedSenderAddress(item);
    if (address != null) addresses.add(address);
    if (addresses.length == 200) break;
  }
  return List.unmodifiable(addresses);
}

/// 当前设备上已关闭的首页提示。
final class OnboardingHints {
  const OnboardingHints({
    this.notifPermissionDismissed = false,
    this.cloudSyncNudgeDismissed = false,
  });

  final bool notifPermissionDismissed;
  final bool cloudSyncNudgeDismissed;
}

/// 通知设置页消费的实时状态快照。
final class NotificationState {
  const NotificationState({
    this.settings = const NotificationSettings(),
    this.mailMutedSenders = const [],
    this.onboardingHints,
    this.settingsLoadFailed = false,
    this.capabilities = NotificationCapabilities.unsupported,
    this.supportedOnPlatform = false,
    this.capabilityProbeFailed = false,
    this.ephemeralDisabled = false,
    this.calendarSyncEnabled = false,
    this.antiDoubleRingActive = false,
    this.calendarFallbackActive = false,
    this.ssoCredentialInvalidated = false,
    this.syncing = false,
    this.scheduledCount = 0,
    this.lastSyncedAt,
    this.errorMessage,
    this.ygdkVisible = true,
    this.ygdkReminder = const YgdkReminderSettings(),
  });

  final NotificationSettings settings;
  final List<String> mailMutedSenders;
  final OnboardingHints? onboardingHints;
  final bool settingsLoadFailed;
  bool get enabled => !settingsLoadFailed && settings.enabled;
  final NotificationCapabilities capabilities;
  final bool supportedOnPlatform;
  final bool capabilityProbeFailed;
  final bool ephemeralDisabled;
  final bool calendarSyncEnabled;
  final bool antiDoubleRingActive;
  final bool calendarFallbackActive;
  final bool ssoCredentialInvalidated;
  final bool syncing;
  final int scheduledCount;
  final DateTime? lastSyncedAt;
  final String? errorMessage;
  final bool ygdkVisible;
  final YgdkReminderSettings ygdkReminder;

  NotificationState copyWith({
    NotificationSettings? settings,
    List<String>? mailMutedSenders,
    OnboardingHints? onboardingHints,
    bool? settingsLoadFailed,
    NotificationCapabilities? capabilities,
    bool? supportedOnPlatform,
    bool? capabilityProbeFailed,
    bool? ephemeralDisabled,
    bool? calendarSyncEnabled,
    bool? antiDoubleRingActive,
    bool? calendarFallbackActive,
    bool? ssoCredentialInvalidated,
    bool? syncing,
    int? scheduledCount,
    DateTime? lastSyncedAt,
    bool clearLastSyncedAt = false,
    String? errorMessage,
    bool clearError = false,
    bool? ygdkVisible,
    YgdkReminderSettings? ygdkReminder,
  }) => NotificationState(
    settings: settings ?? this.settings,
    mailMutedSenders: mailMutedSenders ?? this.mailMutedSenders,
    onboardingHints: onboardingHints ?? this.onboardingHints,
    settingsLoadFailed: settingsLoadFailed ?? this.settingsLoadFailed,
    capabilities: capabilities ?? this.capabilities,
    supportedOnPlatform: supportedOnPlatform ?? this.supportedOnPlatform,
    capabilityProbeFailed: capabilityProbeFailed ?? this.capabilityProbeFailed,
    ephemeralDisabled: ephemeralDisabled ?? this.ephemeralDisabled,
    calendarSyncEnabled: calendarSyncEnabled ?? this.calendarSyncEnabled,
    antiDoubleRingActive: antiDoubleRingActive ?? this.antiDoubleRingActive,
    calendarFallbackActive:
        calendarFallbackActive ?? this.calendarFallbackActive,
    ssoCredentialInvalidated:
        ssoCredentialInvalidated ?? this.ssoCredentialInvalidated,
    syncing: syncing ?? this.syncing,
    scheduledCount: scheduledCount ?? this.scheduledCount,
    lastSyncedAt: clearLastSyncedAt
        ? null
        : (lastSyncedAt ?? this.lastSyncedAt),
    errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    ygdkVisible: ygdkVisible ?? this.ygdkVisible,
    ygdkReminder: ygdkReminder ?? this.ygdkReminder,
  );
}

/// 通知设置界面所需的宿主能力入口。
final class NotificationAccess {
  const NotificationAccess({
    required this.state,
    required this.requestPermission,
    required this.setEnabled,
    required this.updateSettings,
    required this.setYgdkReminderEnabled,
    required this.resync,
    required this.setMailMutedSenders,
    required this.muteMailSender,
    required this.unmuteMailSender,
    required this.dismissNotifPermission,
    required this.dismissCloudSyncNudge,
  });

  final ValueListenable<NotificationState> state;
  final Future<bool> Function() requestPermission;
  final Future<void> Function(bool enabled) setEnabled;
  final Future<void> Function(NotificationSettings settings) updateSettings;
  final Future<void> Function(bool enabled) setYgdkReminderEnabled;
  final Future<void> Function() resync;
  List<String> get mailMutedSenders => state.value.mailMutedSenders;
  bool isMailSenderMuted(String raw) =>
      mailMutedSenders.contains(normalizeMutedSenderAddress(raw));
  final Future<void> Function(Iterable<String> senders) setMailMutedSenders;
  final Future<bool> Function(String address) muteMailSender;
  final Future<void> Function(String address) unmuteMailSender;
  OnboardingHints? get onboardingHints => state.value.onboardingHints;
  final Future<void> Function() dismissNotifPermission;
  final Future<void> Function() dismissCloudSyncNudge;
}
