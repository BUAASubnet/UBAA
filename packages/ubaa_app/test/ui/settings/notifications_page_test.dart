import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/ui/app/profile.dart' show ProfileView;
import 'package:ubaa_app/src/ui/features/agenda/format.dart'
    show SystemCalendarSyncAccess;
import 'package:ubaa_app/src/ui/features/agenda/page/system_calendar_card.dart'
    show AgendaSystemCalendarCard;

const _visualFontFamily = 'UbaaVisualSans';

NotificationAccess _fakeAccess(
  ValueNotifier<NotificationState> state, {
  Future<void> Function(NotificationSettings next)? onUpdateSettings,
}) => NotificationAccess(
  state: state,
  setMailMutedSenders: (senders) async {
    state.value = state.value.copyWith(
      mailMutedSenders: normalizeMailMutedSenders(senders),
    );
  },
  muteMailSender: (raw) async {
    final normalized = normalizeMutedSenderAddress(raw);
    if (normalized == null) return false;
    if (state.value.mailMutedSenders.contains(normalized)) return true;
    if (state.value.mailMutedSenders.length >= 200) return false;
    final next = {...state.value.mailMutedSenders, normalized};
    state.value = state.value.copyWith(
      mailMutedSenders: List.unmodifiable(next),
    );
    return true;
  },
  unmuteMailSender: (raw) async {
    final normalized =
        normalizeMutedSenderAddress(raw) ?? raw.trim().toLowerCase();
    final next = state.value.mailMutedSenders
        .where((s) => s != normalized)
        .toList(growable: false);
    state.value = state.value.copyWith(mailMutedSenders: next);
  },
  dismissNotifPermission: () async {
    final hints = state.value.onboardingHints ?? const OnboardingHints();
    state.value = state.value.copyWith(
      onboardingHints: OnboardingHints(
        notifPermissionDismissed: true,
        cloudSyncNudgeDismissed: hints.cloudSyncNudgeDismissed,
      ),
    );
  },
  dismissCloudSyncNudge: () async {
    final hints = state.value.onboardingHints ?? const OnboardingHints();
    state.value = state.value.copyWith(
      onboardingHints: OnboardingHints(
        notifPermissionDismissed: hints.notifPermissionDismissed,
        cloudSyncNudgeDismissed: true,
      ),
    );
  },
  requestPermission: () async {
    final caps = state.value.capabilities;
    state.value = state.value.copyWith(
      capabilities: NotificationCapabilities(
        supported: caps.supported,
        permissionStatus: NotificationPermissionStatus.granted,
        canScheduleLocal: caps.canScheduleLocal,
        supportsAgentReminder: caps.supportsAgentReminder,
        supportsBackgroundPoll: caps.supportsBackgroundPoll,
      ),
    );
    return true;
  },
  setEnabled: (enabled) async {
    state.value = state.value.copyWith(
      settings: state.value.settings.copyWith(enabled: enabled),
    );
  },
  updateSettings:
      onUpdateSettings ??
      (next) async {
        state.value = state.value.copyWith(settings: next);
      },
  setYgdkReminderEnabled: (enabled) async {
    state.value = state.value.copyWith(
      ygdkReminder: state.value.ygdkReminder.copyWith(
        enabled: enabled,
        manualEnabled: enabled,
      ),
    );
  },
  resync: () async {},
);

Future<void> _loadRealFonts(WidgetTester tester) async {
  final home = Platform.environment['HOME'] ?? '';
  final fontDir =
      [
        Platform.environment['UBAA_STORE_FONT_DIR'],
        '$home/Library/Fonts',
        '/Library/Fonts',
        '/usr/share/fonts/opentype/noto',
      ].whereType<String>().firstWhere(
        (dir) => File('$dir/NotoSansCJKsc-Regular.otf').existsSync(),
        orElse: () => '',
      );
  final flutterRoot = Platform.environment['FLUTTER_ROOT'] ?? '';
  final iconsFile = File(
    '$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  await tester.runAsync(() async {
    if (fontDir.isNotEmpty) {
      final loader = FontLoader(_visualFontFamily);
      for (final weight in ['Regular', 'Medium', 'Bold']) {
        final file = File('$fontDir/NotoSansCJKsc-$weight.otf');
        if (file.existsSync()) {
          loader.addFont(
            Future.value(ByteData.sublistView(await file.readAsBytes())),
          );
        }
      }
      await loader.load();
    }
    if (iconsFile.existsSync()) {
      await (FontLoader('MaterialIcons')..addFont(
            Future.value(ByteData.sublistView(await iconsFile.readAsBytes())),
          ))
          .load();
    }
  });
}

void main() {
  testWidgets('通知设置页交互：权限引导、精简文案、滑动条预览与单次提交、无回弹与 YGDK 同步', (tester) async {
    final updates = <NotificationSettings>[];
    final state = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: true,
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.notDetermined,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        ),
        settings: NotificationSettings(enabled: true),
        calendarSyncEnabled: true,
        antiDoubleRingActive: true,
        scheduledCount: 12,
        ygdkVisible: true,
        ygdkReminder: YgdkReminderSettings(enabled: true),
      ),
    );
    addTearDown(state.dispose);
    final access = _fakeAccess(
      state,
      onUpdateSettings: (next) async {
        updates.add(next);
        // 故意不立即写回 state，用于验证抬手后不会回弹闪烁。
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: NotificationsSettingsPage(access: access),
      ),
    );
    await tester.pumpAndSettle();

    // 权限横幅出现，点击「开启通知权限」后横幅消失。
    expect(
      find.byKey(const ValueKey('notifications-permission-banner')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('notifications-request-permission-btn')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('notifications-permission-banner')),
      findsNothing,
    );

    // 正常状态常驻的防双响卡片已移除。
    expect(
      find.byKey(const ValueKey('notifications-anti-double-ring-banner')),
      findsNothing,
    );
    expect(find.text('已排期 12 条提醒'), findsOneWidget);

    // 拖动课程提前时间滑动条：拖动中只更新本地徽章预览，不触发提交；抬手单次提交且不回弹。
    final sliderRow = find.byKey(
      const ValueKey('notifications-schedule-lead-slider'),
    );
    final sliderFinder = find.descendant(
      of: sliderRow,
      matching: find.byType(Slider),
    );
    expect(
      find.descendant(of: sliderRow, matching: find.text('15 分钟')),
      findsOneWidget,
    );
    final rect = tester.getRect(sliderFinder);
    final startOffset = Offset(
      rect.left + rect.width * ((15 - 5) / 55),
      rect.center.dy,
    );
    final endOffset = Offset(
      rect.left + rect.width * ((40 - 5) / 55),
      rect.center.dy,
    );
    final gesture = await tester.startGesture(startOffset);
    await gesture.moveTo(
      Offset(rect.left + rect.width * ((30 - 5) / 55), rect.center.dy),
    );
    await tester.pump();
    // 拖动过程中不写回，徽章已实时刷新。
    expect(updates, isEmpty);
    expect(
      find.descendant(of: sliderRow, matching: find.text('15 分钟')),
      findsNothing,
    );

    await gesture.moveTo(endOffset);
    await tester.pump();
    expect(updates, isEmpty);

    await gesture.up();
    await tester.pump();
    expect(updates, hasLength(1));
    final committed = updates.single.scheduleLeadMinutes;
    expect(committed, inInclusiveRange(35, 45));
    // 异步回流前仍显示已提交值，不会回弹到 15 分钟。
    expect(
      find.descendant(of: sliderRow, matching: find.text('$committed 分钟')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sliderRow, matching: find.text('15 分钟')),
      findsNothing,
    );

    // 异步回流写入新值后保持一致。
    state.value = state.value.copyWith(settings: updates.single);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: sliderRow, matching: find.text('$committed 分钟')),
      findsOneWidget,
    );

    // 切换 YGDK 唯一权威开关。
    final ygdkSwitch = find.byKey(const ValueKey('notifications-ygdk-switch'));
    await tester.ensureVisible(ygdkSwitch);
    await tester.tap(ygdkSwitch);
    await tester.pumpAndSettle();
    expect(state.value.ygdkReminder.enabled, isFalse);
  });

  testWidgets('桌面端显示优雅不支持提示且禁用开关', (tester) async {
    final state = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: false,
        capabilities: NotificationCapabilities.unsupported,
      ),
    );
    addTearDown(state.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: NotificationsSettingsPage(access: _fakeAccess(state)),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('notifications-unsupported-banner')),
      findsOneWidget,
    );
    final master = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('notifications-master-switch')),
    );
    expect(master.onChanged, isNull);
  });

  testWidgets('OHOS 无代理提醒 ACL 场景显示系统日历降级横幅且无彩色延迟大卡片', (tester) async {
    final state = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: true,
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: false,
          supportsAgentReminder: false,
          supportsBackgroundPoll: true,
        ),
        settings: NotificationSettings(
          enabled: true,
          mailEnabled: true,
          dormitoryEnabled: true,
        ),
        calendarSyncEnabled: true,
        calendarFallbackActive: true,
        ygdkVisible: true,
        ygdkReminder: YgdkReminderSettings(enabled: true),
      ),
    );
    addTearDown(state.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.dark(),
        home: NotificationsSettingsPage(access: _fakeAccess(state)),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('notifications-ohos-calendar-fallback-banner')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('notifications-ohos-delay-banner')),
      findsNothing,
    );
    expect(find.text('已开启 · 系统日历提醒'), findsOneWidget);
  });

  // 官方 SDK 无 ohos 枚举，鸿蒙 SDK 同时运行正反两组平台用例。
  for (final platform in TargetPlatform.values.where(
    (p) => p.name == 'ohos' || p == TargetPlatform.android,
  )) {
    testWidgets('动态推送底部脚注区分平台 ${platform.name}', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        final state = ValueNotifier<NotificationState>(
          const NotificationState(
            supportedOnPlatform: true,
            capabilities: NotificationCapabilities(
              supported: true,
              permissionStatus: NotificationPermissionStatus.granted,
              canScheduleLocal: false,
              supportsAgentReminder: false,
              supportsBackgroundPoll: true,
            ),
          ),
        );
        addTearDown(state.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: NotificationsSettingsPage(access: _fakeAccess(state)),
          ),
        );
        await tester.scrollUntilVisible(find.text('动态推送'), 200);
        expect(
          find.byKey(const ValueKey('notifications-ohos-delay-banner')),
          findsNothing,
        );
        final ohosNote = find.textContaining('受系统省电策略限制，动态推送可能延迟');
        final mobileNote = find.textContaining('后台定期检查，成绩与作业使用本机凭据静默刷新');
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('notifications-sso-updates-switch')),
          200,
        );
        // 继续小步滚动确保 ListView 底部脚注进入视口。
        await tester.drag(find.byType(ListView), const Offset(0, -160));
        await tester.pumpAndSettle();
        expect(
          ohosNote,
          platform.name == 'ohos' ? findsOneWidget : findsNothing,
        );
        expect(
          mobileNote,
          platform.name == 'ohos' ? findsNothing : findsOneWidget,
        );
        state.value = state.value.copyWith(
          capabilities: NotificationCapabilities.unsupported,
        );
        await tester.pumpAndSettle();
        expect(ohosNote, findsNothing);
        expect(mobileNote, findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('supportsBackgroundPoll=false 时后台推送开关禁用并显示暂不支持提示', (
    tester,
  ) async {
    final state = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: true,
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: false,
        ),
        settings: NotificationSettings(enabled: true),
        ygdkVisible: true,
      ),
    );
    addTearDown(state.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: NotificationsSettingsPage(access: _fakeAccess(state)),
      ),
    );
    await tester.pumpAndSettle();

    // 本地开关仍可编辑。
    final scheduleSwitch = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('notifications-schedule-exam-switch')),
    );
    expect(scheduleSwitch.onChanged, isNotNull);

    // 动态推送区域显示暂不支持提示，且三个后台开关均禁用。
    final upcomingBanner = find.byKey(
      const ValueKey('notifications-background-upcoming-banner'),
    );
    await tester.scrollUntilVisible(upcomingBanner, 200);
    expect(upcomingBanner, findsOneWidget);

    for (final key in const [
      'notifications-mail-switch',
      'notifications-dormitory-switch',
      'notifications-sso-updates-switch',
    ]) {
      final tileFinder = find.byKey(ValueKey(key));
      await tester.scrollUntilVisible(tileFinder, 200);
      final tile = tester.widget<SwitchListTile>(tileFinder);
      expect(tile.onChanged, isNull, reason: key);
      expect(tile.subtitle, isNull, reason: '$key should not repeat 暂不支持');
    }
    expect(find.text('暂不支持'), findsNothing);
    expect(find.text('隐私与免打扰'), findsNothing);
    expect(
      find.byKey(const ValueKey('notifications-lock-screen-privacy-switch')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('notifications-dnd-switch')),
      findsNothing,
    );
  });

  testWidgets('supportsBackgroundPoll=true 时解锁动态推送并显示凭据失效错误提示', (tester) async {
    final state = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: true,
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        ),
        settings: NotificationSettings(
          enabled: true,
          mailEnabled: false,
          dormitoryEnabled: false,
          ssoUpdatesEnabled: false,
        ),
        ygdkVisible: true,
      ),
    );
    addTearDown(state.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: NotificationsSettingsPage(access: _fakeAccess(state)),
      ),
    );
    await tester.pumpAndSettle();

    final mailFinder = find.byKey(const ValueKey('notifications-mail-switch'));
    await tester.scrollUntilVisible(mailFinder, 200);
    expect(tester.widget<SwitchListTile>(mailFinder).onChanged, isNotNull);
    await tester.ensureVisible(mailFinder);
    await tester.pumpAndSettle();
    await tester.tap(mailFinder);
    await tester.pumpAndSettle();
    expect(state.value.settings.mailEnabled, isTrue);

    final dormFinder = find.byKey(
      const ValueKey('notifications-dormitory-switch'),
    );
    await tester.scrollUntilVisible(dormFinder, 200);
    expect(find.text('低于 20 度时提醒'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(dormFinder).onChanged, isNotNull);
    await tester.tap(dormFinder);
    await tester.pumpAndSettle();
    expect(state.value.settings.dormitoryEnabled, isTrue);
    expect(find.text('低于 20 度时提醒'), findsNothing);
    expect(find.text('10度'), findsOneWidget);
    expect(find.text('20度'), findsOneWidget);
    expect(find.text('30度'), findsOneWidget);
    expect(find.text('50度'), findsOneWidget);

    final ssoFinder = find.byKey(
      const ValueKey('notifications-sso-updates-switch'),
    );
    await tester.scrollUntilVisible(ssoFinder, 200);
    final ssoTile = tester.widget<SwitchListTile>(ssoFinder);
    expect(ssoTile.onChanged, isNotNull);
    expect(ssoTile.value, isFalse);
    expect(find.text('新出成绩与作业更新'), findsOneWidget);
    await tester.tap(ssoFinder);
    await tester.pumpAndSettle();
    expect(state.value.settings.ssoUpdatesEnabled, isTrue);

    // 凭据失效后，开关副标题以 error 色提示重新登录后恢复。
    state.value = state.value.copyWith(ssoCredentialInvalidated: true);
    await tester.pumpAndSettle();
    final invalidText = tester.widget<Text>(find.text('登录凭据已失效，重新登录后恢复'));
    expect(invalidText.style?.color, UbaaTheme.light().colorScheme.error);
  });

  testWidgets('ProfileView 与设置页显示精简通知状态文案', (tester) async {
    final state = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: false,
        capabilityProbeFailed: true,
      ),
    );
    addTearDown(state.dispose);
    final access = _fakeAccess(state);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: ProfileView(
            user: null,
            settingsOnly: true,
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
            notifications: access,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-notifications')), findsNothing);
    expect(find.text('提醒与同步'), findsNothing);

    state.value = const NotificationState(
      supportedOnPlatform: true,
      ephemeralDisabled: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('提醒与同步'), findsOneWidget);
    expect(find.text('临时模式下不可用'), findsOneWidget);

    state.value = const NotificationState(
      supportedOnPlatform: true,
      capabilityProbeFailed: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('无法读取通知状态'), findsOneWidget);

    state.value = const NotificationState(
      supportedOnPlatform: true,
      capabilities: NotificationCapabilities(
        supported: true,
        permissionStatus: NotificationPermissionStatus.denied,
        canScheduleLocal: true,
        supportsAgentReminder: true,
        supportsBackgroundPoll: true,
      ),
      settings: NotificationSettings(enabled: true),
    );
    await tester.pumpAndSettle();
    expect(find.text('未开启系统通知权限'), findsOneWidget);

    state.value = const NotificationState(
      supportedOnPlatform: true,
      capabilities: NotificationCapabilities(
        supported: true,
        permissionStatus: NotificationPermissionStatus.granted,
        canScheduleLocal: true,
        supportsAgentReminder: true,
        supportsBackgroundPoll: true,
      ),
      settings: NotificationSettings(enabled: true),
      syncing: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('正在同步提醒…'), findsOneWidget);

    state.value = const NotificationState(
      supportedOnPlatform: true,
      capabilities: NotificationCapabilities(
        supported: true,
        permissionStatus: NotificationPermissionStatus.granted,
        canScheduleLocal: false,
        supportsAgentReminder: false,
        supportsBackgroundPoll: true,
      ),
      settings: NotificationSettings(enabled: true),
      calendarFallbackActive: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('需开启系统日历同步'), findsOneWidget);

    state.value = state.value.copyWith(calendarSyncEnabled: true);
    await tester.pumpAndSettle();
    expect(find.text('已开启 · 系统日历提醒'), findsOneWidget);

    state.value = const NotificationState(
      supportedOnPlatform: true,
      capabilities: NotificationCapabilities(
        supported: true,
        permissionStatus: NotificationPermissionStatus.granted,
        canScheduleLocal: true,
        supportsAgentReminder: true,
        supportsBackgroundPoll: true,
      ),
      settings: NotificationSettings(enabled: true),
      scheduledCount: 5,
    );
    await tester.pumpAndSettle();
    expect(find.text('已开启 · 已排期 5 条'), findsOneWidget);

    state.value = const NotificationState(
      supportedOnPlatform: true,
      capabilities: NotificationCapabilities(
        supported: true,
        permissionStatus: NotificationPermissionStatus.granted,
        canScheduleLocal: true,
        supportsAgentReminder: true,
        supportsBackgroundPoll: true,
      ),
      settings: NotificationSettings(enabled: true),
    );
    await tester.pumpAndSettle();
    expect(find.text('已开启'), findsOneWidget);

    state.value = const NotificationState(
      supportedOnPlatform: true,
      settings: NotificationSettings(enabled: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('已关闭'), findsOneWidget);

    // 设置页在开启但未授权系统通知权限且无系统日历降级时显示「未开启系统通知权限」。
    state.value = const NotificationState(
      supportedOnPlatform: true,
      capabilities: NotificationCapabilities(
        supported: true,
        permissionStatus: NotificationPermissionStatus.denied,
        canScheduleLocal: true,
        supportsAgentReminder: true,
        supportsBackgroundPoll: true,
      ),
      settings: NotificationSettings(enabled: true),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: NotificationsSettingsPage(access: access),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('未开启系统通知权限'), findsOneWidget);

    // 打开设置页验证探测失败横幅。
    state.value = const NotificationState(
      supportedOnPlatform: false,
      capabilityProbeFailed: true,
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('notifications-probe-failed-banner')),
      findsOneWidget,
    );
  });

  testWidgets('发件人免打扰子行与弹窗支持外部域名、校验、去重与上限', (tester) async {
    final state = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: true,
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        ),
        settings: NotificationSettings(enabled: true, mailEnabled: true),
        mailMutedSenders: ['digest@example.com'],
      ),
    );
    addTearDown(state.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: NotificationsSettingsPage(access: _fakeAccess(state)),
      ),
    );
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('notifications-mail-muted-senders'));
    await tester.scrollUntilVisible(row, 200);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    expect(find.text('已屏蔽 1 个'), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mail-muted-senders-dialog')),
      findsOneWidget,
    );
    expect(find.text('digest@example.com'), findsOneWidget);

    // 非法输入
    await tester.enterText(
      find.byKey(const ValueKey('mail-muted-input')),
      'not-an-email',
    );
    await tester.tap(find.byKey(const ValueKey('mail-muted-add')));
    await tester.pumpAndSettle();
    expect(find.text('请输入有效的邮箱地址'), findsOneWidget);

    // 重复输入
    await tester.enterText(
      find.byKey(const ValueKey('mail-muted-input')),
      'DIGEST@example.com',
    );
    await tester.tap(find.byKey(const ValueKey('mail-muted-add')));
    await tester.pumpAndSettle();
    expect(find.text('该发件人已在免打扰名单中'), findsOneWidget);

    // 添加外部域名邮箱
    await tester.enterText(
      find.byKey(const ValueKey('mail-muted-input')),
      'NoReply@Newsletter.org',
    );
    await tester.tap(find.byKey(const ValueKey('mail-muted-add')));
    await tester.pumpAndSettle();
    expect(state.value.mailMutedSenders, [
      'digest@example.com',
      'noreply@newsletter.org',
    ]);

    // 移除一条
    await tester.tap(
      find.byKey(const ValueKey('mail-muted-remove-digest@example.com')),
    );
    await tester.pumpAndSettle();
    expect(state.value.mailMutedSenders, ['noreply@newsletter.org']);

    // 200 上限校验
    state.value = state.value.copyWith(
      mailMutedSenders: [for (var i = 0; i < 200; i++) 's$i@example.com'],
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mail-muted-input')),
      'extra@example.com',
    );
    await tester.ensureVisible(find.byKey(const ValueKey('mail-muted-add')));
    await tester.tap(find.byKey(const ValueKey('mail-muted-add')));
    await tester.pumpAndSettle();
    expect(find.text('最多可屏蔽 200 个发件人'), findsOneWidget);

    // 畸形邮箱地址在 Dart 层即校验拦截，避免透传后端报通用保存失败。
    for (final invalid in const [
      'user@a..b',
      'user@:bad',
      '.user@a.com',
      'user@.a.com',
      'user@测试.com',
    ]) {
      await tester.enterText(
        find.byKey(const ValueKey('mail-muted-input')),
        invalid,
      );
      await tester.tap(find.byKey(const ValueKey('mail-muted-add')));
      await tester.pumpAndSettle();
      expect(find.text('请输入有效的邮箱地址'), findsOneWidget, reason: invalid);
    }

    await tester.tap(find.byKey(const ValueKey('mail-muted-done')));
    await tester.pumpAndSettle();
    expect(find.text('已屏蔽 200 个'), findsOneWidget);
  });

  testWidgets('OHOS 无代理提醒 ACL 场景区分系统日历关闭、权限拒绝与就绪状态', (tester) async {
    final notifyState = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: true,
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: false,
          supportsAgentReminder: false,
          supportsBackgroundPoll: true,
        ),
        settings: NotificationSettings(enabled: true),
        calendarSyncEnabled: false,
        calendarFallbackActive: true,
      ),
    );
    final calState = ValueNotifier<SystemCalendarSyncState>(
      const SystemCalendarSyncState(
        settings: SystemCalendarSyncSettings(enabled: false),
      ),
    );
    addTearDown(() {
      notifyState.dispose();
      calState.dispose();
    });
    final calAccess = SystemCalendarSyncAccess(
      state: calState,
      setEnabled: (_) async {},
      updateSources: (_) async {},
      setIncludeCompleted: (_) async {},
      syncNow: () async {},
      openAppSettings: () async {},
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: NotificationsSettingsPage(
          access: _fakeAccess(notifyState),
          systemCalendar: calAccess,
          onOpenSystemCalendar: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 日历同步关闭时，不得误报「已开启 · 系统日历提醒」。
    expect(find.text('需开启系统日历同步以接收定时提醒'), findsOneWidget);
    expect(find.text('当前系统不支持后台代理提醒，开启系统日历同步后将通过日历触发课前与待办提醒。'), findsOneWidget);
    expect(find.text('开启系统日历同步'), findsOneWidget);
    expect(find.text('需开启系统日历同步'), findsOneWidget);
    expect(find.text('已开启 · 系统日历提醒'), findsNothing);
    expect(find.text('已改用系统日历提醒'), findsNothing);

    // 权限拒绝时显示「日历权限未开启」。
    calState.value = const SystemCalendarSyncState(
      settings: SystemCalendarSyncSettings(enabled: true),
      phase: SystemCalendarSyncPhase.permissionDenied,
    );
    await tester.pumpAndSettle();
    expect(find.text('日历权限未开启'), findsAtLeastNWidgets(1));
    expect(find.text('已开启 · 系统日历提醒'), findsNothing);

    // 开启且同步成功时切换为「已改用系统日历提醒」与「已开启 · 系统日历提醒」。
    calState.value = const SystemCalendarSyncState(
      settings: SystemCalendarSyncSettings(enabled: true),
      phase: SystemCalendarSyncPhase.synced,
      syncedCount: 5,
    );
    await tester.pumpAndSettle();
    expect(find.text('已改用系统日历提醒'), findsOneWidget);
    expect(find.text('已开启 · 系统日历提醒'), findsOneWidget);
  });

  testWidgets('通知设置页与系统日历卡片双向互链，防双响文案随通知状态实时更新', (tester) async {
    var calendarOpens = 0;
    var notifOpens = 0;
    final state = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: true,
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: false,
          supportsAgentReminder: false,
          supportsBackgroundPoll: true,
        ),
        settings: NotificationSettings(enabled: true),
        calendarSyncEnabled: false,
        calendarFallbackActive: true,
      ),
    );
    addTearDown(state.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: NotificationsSettingsPage(
          access: _fakeAccess(state),
          onOpenSystemCalendar: () => calendarOpens++,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('notifications-fallback-open-calendar')),
    );
    await tester.pumpAndSettle();
    expect(calendarOpens, 1);

    final footer = find.byKey(
      const ValueKey('notifications-open-system-calendar'),
    );
    await tester.scrollUntilVisible(footer, 200);
    await tester.ensureVisible(footer);
    await tester.pumpAndSettle();
    await tester.tap(footer);
    await tester.pumpAndSettle();
    expect(calendarOpens, 2);

    // 验证 AgendaSystemCalendarCard 反向链接与 notificationsState 响应式更新
    final calState = ValueNotifier<SystemCalendarSyncState>(
      const SystemCalendarSyncState(
        settings: SystemCalendarSyncSettings(enabled: true),
        phase: SystemCalendarSyncPhase.synced,
        syncedCount: 6,
      ),
    );
    addTearDown(calState.dispose);
    state.value = state.value.copyWith(antiDoubleRingActive: false);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: AgendaSystemCalendarCard(
            access: SystemCalendarSyncAccess(
              state: calState,
              setEnabled: (_) async {},
              updateSources: (_) async {},
              setIncludeCompleted: (_) async {},
              syncNow: () async {},
              openAppSettings: () async {},
            ),
            notificationsState: state,
            onOpenNotifications: () => notifOpens++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('UBAA 本地提醒已开启，日历事件已自动静音防双响'), findsNothing);
    state.value = state.value.copyWith(antiDoubleRingActive: true);
    await tester.pumpAndSettle();
    expect(find.text('UBAA 本地提醒已开启，日历事件已自动静音防双响'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('system-calendar-open-notifications')),
    );
    await tester.pumpAndSettle();
    expect(notifOpens, 1);
  });

  testWidgets('无头视觉自检出图（默认不落盘，需设置 UBAA_VISUAL_DUMP_DIR）', (tester) async {
    final explicitDir = Platform.environment['UBAA_VISUAL_DUMP_DIR']?.trim();
    if (explicitDir == null || explicitDir.isEmpty) {
      return;
    }
    final dumpDir = explicitDir;

    await _loadRealFonts(tester);
    final previousShadows = debugDisableShadows;
    debugDisableShadows = false;
    UbaaTheme.debugFontFamily = _visualFontFamily;
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(393 * 2, 1240 * 2);
    final padding = const FakeViewPadding(top: 44 * 2, bottom: 24 * 2);
    tester.view.padding = padding;
    tester.view.viewPadding = padding;

    try {
      final outDir = Directory(dumpDir);
      await tester.runAsync(() async {
        await outDir.create(recursive: true);
        await Process.run('chmod', ['700', outDir.path]);
      });

      Future<void> capture(
        String fileName,
        ThemeData theme,
        NotificationState initial,
      ) async {
        final key = GlobalKey();
        final state = ValueNotifier<NotificationState>(initial);
        try {
          await tester.pumpWidget(
            RepaintBoundary(
              key: key,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: theme,
                home: NotificationsSettingsPage(access: _fakeAccess(state)),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = (await tester.runAsync(
            () => boundary.toImage(pixelRatio: 2),
          ))!;
          try {
            await tester.runAsync(() async {
              final bytes = (await image.toByteData(
                format: ui.ImageByteFormat.png,
              ))!;
              await File('${outDir.path}/$fileName').writeAsBytes(
                bytes.buffer.asUint8List(
                  bytes.offsetInBytes,
                  bytes.lengthInBytes,
                ),
                flush: true,
              );
            });
          } finally {
            image.dispose();
          }
        } finally {
          state.dispose();
        }
      }

      const defaultEnabledState = NotificationState(
        supportedOnPlatform: true,
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        ),
        settings: NotificationSettings(
          enabled: true,
          scheduleExamEnabled: true,
          scheduleLeadMinutes: 15,
          agendaDdlEnabled: true,
          ddlLeadMinutes: 30,
          mailEnabled: true,
          dormitoryEnabled: true,
          dormitoryLowThreshold: 20.0,
          ssoUpdatesEnabled: true,
        ),
        calendarSyncEnabled: true,
        antiDoubleRingActive: true,
        scheduledCount: 18,
        ygdkVisible: true,
        ygdkReminder: YgdkReminderSettings(enabled: true),
      );

      await capture(
        'notifications_light.png',
        UbaaTheme.light(),
        defaultEnabledState,
      );
      await capture(
        'notifications_dark.png',
        UbaaTheme.dark(),
        defaultEnabledState,
      );
    } finally {
      debugDisableShadows = previousShadows;
      UbaaTheme.debugFontFamily = null;
      tester.view.reset();
    }
  });
}
