import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/ui/app/profile.dart' show ProfileView;

const _visualFontFamily = 'UbaaVisualSans';

NotificationAccess _fakeAccess(ValueNotifier<NotificationState> state) =>
    NotificationAccess(
      state: state,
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
      updateSettings: (next) async {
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
  testWidgets('通知设置页交互：权限引导、提前量切换、YGDK 同步与免打扰说明', (tester) async {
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
    final access = _fakeAccess(state);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: NotificationsSettingsPage(access: access),
      ),
    );
    await tester.pumpAndSettle();

    // 权限横幅出现，点击「请求通知权限」后横幅消失。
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

    // 防双响提示卡片可见。
    expect(
      find.byKey(const ValueKey('notifications-anti-double-ring-banner')),
      findsOneWidget,
    );

    // 切换课程提前量为 30 分钟。
    await tester.tap(find.text('30 分钟').first);
    await tester.pumpAndSettle();
    expect(state.value.settings.scheduleLeadMinutes, 30);

    // 切换 YGDK 唯一权威开关。
    final ygdkSwitch = find.byKey(const ValueKey('notifications-ygdk-switch'));
    await tester.ensureVisible(ygdkSwitch);
    await tester.tap(ygdkSwitch);
    await tester.pumpAndSettle();
    expect(state.value.ygdkReminder.enabled, isFalse);

    // 免打扰明确说明绝不静音本地定时提醒。
    final dndSwitch = find.byKey(const ValueKey('notifications-dnd-switch'));
    await tester.ensureVisible(dndSwitch);
    expect(find.textContaining('绝不静音课程、考试和日程 DDL 等本地定时提醒'), findsOneWidget);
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

  testWidgets('OHOS 无代理提醒 ACL 场景显示 CalendarKit 降级横幅', (tester) async {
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
  });

  // 官方 SDK 无 ohos 枚举，鸿蒙 SDK 同时运行正反两组平台用例。
  for (final platform in TargetPlatform.values.where(
    (p) => p.name == 'ohos' || p == TargetPlatform.android,
  )) {
    testWidgets('仅鸿蒙后台轮询可用时说明系统调度间隔 ${platform.name}', (tester) async {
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
        await tester.scrollUntilVisible(find.text('后台动态推送'), 200);
        final notice = find.textContaining('活跃应用 ≥2 小时、常用 ≥4 小时、普通 ≥24 小时');
        expect(notice, platform.name == 'ohos' ? findsOneWidget : findsNothing);
        final ohosOcrNote = find.textContaining('鸿蒙后台不启用验证码识别');
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('notifications-sso-updates-switch')),
          200,
        );
        expect(
          ohosOcrNote,
          platform.name == 'ohos' ? findsOneWidget : findsNothing,
        );
        state.value = state.value.copyWith(
          capabilities: NotificationCapabilities.unsupported,
        );
        await tester.pumpAndSettle();
        expect(notice, findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('supportsBackgroundPoll=false 时后台推送开关禁用并显示即将支持提示', (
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

    // 后台动态推送区域显示即将支持提示，且三个后台开关均禁用。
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
    }
  });

  testWidgets('supportsBackgroundPoll=true 时解锁邮箱、宿舍低电量与普通 SSO 成绩/作业开关', (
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
          supportsBackgroundPoll: true,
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

    final mailFinder = find.byKey(const ValueKey('notifications-mail-switch'));
    await tester.scrollUntilVisible(mailFinder, 200);
    expect(tester.widget<SwitchListTile>(mailFinder).onChanged, isNotNull);
    await tester.tap(mailFinder);
    await tester.pumpAndSettle();
    expect(state.value.settings.mailEnabled, isTrue);

    final dormFinder = find.byKey(
      const ValueKey('notifications-dormitory-switch'),
    );
    await tester.scrollUntilVisible(dormFinder, 200);
    expect(tester.widget<SwitchListTile>(dormFinder).onChanged, isNotNull);
    await tester.tap(dormFinder);
    await tester.pumpAndSettle();
    expect(state.value.settings.dormitoryEnabled, isTrue);

    final ssoFinder = find.byKey(
      const ValueKey('notifications-sso-updates-switch'),
    );
    await tester.scrollUntilVisible(ssoFinder, 200);
    final ssoTile = tester.widget<SwitchListTile>(ssoFinder);
    expect(ssoTile.onChanged, isNotNull);
    expect(ssoTile.value, isFalse);
    expect(
      find.textContaining('使用本机已保存的学校账号凭据，以普通 SSO 在后台静默刷新'),
      findsOneWidget,
    );
    await tester.tap(ssoFinder);
    await tester.pumpAndSettle();
    expect(state.value.settings.ssoUpdatesEnabled, isTrue);

    // 凭据失效后，开关副标题提示重新登录后恢复。
    state.value = state.value.copyWith(ssoCredentialInvalidated: true);
    await tester.pumpAndSettle();
    expect(find.textContaining('凭据已失效，重新登录后恢复'), findsOneWidget);
  });

  testWidgets('能力探测失败与临时模式在 ProfileView 与设置页显示准确文案', (tester) async {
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
    expect(find.text('通知能力探测失败，请稍后重试'), findsOneWidget);
    expect(find.text('当前桌面平台暂不支持'), findsNothing);

    state.value = const NotificationState(
      supportedOnPlatform: false,
      ephemeralDisabled: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('临时模式下已停用通知'), findsOneWidget);

    // 打开设置页验证探测失败横幅。
    state.value = const NotificationState(
      supportedOnPlatform: false,
      capabilityProbeFailed: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: NotificationsSettingsPage(access: access),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('notifications-probe-failed-banner')),
      findsOneWidget,
    );
  });

  testWidgets('无头视觉自检出图（仅在 UBAA_VISUAL_DUMP_DIR 指定时落盘）', (tester) async {
    final dumpDir = Platform.environment['UBAA_VISUAL_DUMP_DIR'];
    if (dumpDir == null || dumpDir.trim().isEmpty) return;

    await _loadRealFonts(tester);
    final previousShadows = debugDisableShadows;
    debugDisableShadows = false;
    UbaaTheme.debugFontFamily = _visualFontFamily;
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(393 * 2, 1520 * 2);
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

      // 1. Mobile light enabled state (anti-double-ring + local + DND + background)
      await capture(
        'notifications_settings_light.png',
        UbaaTheme.light(),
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
            scheduleExamEnabled: true,
            scheduleLeadMinutes: 15,
            agendaDdlEnabled: true,
            ddlLeadMinutes: 30,
            hideDetailsOnLockScreen: true,
            dndEnabled: true,
            mailEnabled: true,
            dormitoryEnabled: true,
            dormitoryLowThreshold: 20.0,
            ssoUpdatesEnabled: false,
          ),
          calendarSyncEnabled: true,
          antiDoubleRingActive: true,
          scheduledCount: 18,
          ygdkVisible: true,
          ygdkReminder: YgdkReminderSettings(enabled: true),
        ),
      );

      // 2. OHOS no-ACL CalendarKit fallback / dark mode state (background polling disabled)
      await capture(
        'notifications_settings_ohos_dark.png',
        UbaaTheme.dark(),
        const NotificationState(
          supportedOnPlatform: true,
          capabilities: NotificationCapabilities(
            supported: true,
            permissionStatus: NotificationPermissionStatus.notDetermined,
            canScheduleLocal: false,
            supportsAgentReminder: false,
            supportsBackgroundPoll: false,
          ),
          settings: NotificationSettings(
            enabled: true,
            scheduleExamEnabled: true,
            scheduleLeadMinutes: 15,
            agendaDdlEnabled: true,
            ddlLeadMinutes: 30,
            hideDetailsOnLockScreen: false,
            dndEnabled: true,
            mailEnabled: false,
            dormitoryEnabled: false,
            dormitoryLowThreshold: 20.0,
            ssoUpdatesEnabled: false,
          ),
          calendarSyncEnabled: true,
          calendarFallbackActive: true,
          scheduledCount: 0,
          ygdkVisible: true,
          ygdkReminder: YgdkReminderSettings(enabled: true),
        ),
      );
    } finally {
      debugDisableShadows = previousShadows;
      UbaaTheme.debugFontFamily = null;
      tester.view.reset();
    }
  });
}
