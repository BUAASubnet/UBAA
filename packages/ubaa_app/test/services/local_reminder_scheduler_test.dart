import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeAgendaFeature,
        BridgeAgendaNavigation,
        BridgeAgendaTime,
        BridgeLocalReminderItem,
        BridgeReminderTargetKind,
        ReminderChannel,
        ReminderSource;

BridgeLocalReminderItem _reminder({
  required String id,
  required ReminderSource source,
  required ReminderChannel channel,
  required String title,
  required String rfc3339,
  String body = '',
  String? location,
  BridgeAgendaNavigation? nav,
}) => BridgeLocalReminderItem(
  id: id,
  source: source,
  channel: channel,
  title: title,
  body: body,
  location: location,
  eventAt: BridgeAgendaTime(rfc3339: rfc3339, timezone: 'Asia/Shanghai'),
  targetKind: switch (source) {
    ReminderSource.custom => BridgeReminderTargetKind.local,
    ReminderSource.libBookBookings => BridgeReminderTargetKind.seat,
    ReminderSource.libraryLoans => BridgeReminderTargetKind.loan,
    _ => BridgeReminderTargetKind.school,
  },
  schoolNavigation: nav,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const owner = '0123456789abcdef0123456789abcdef';
  final now = DateTime.parse('2026-11-16T08:00:00+08:00');

  test('覆盖全部 11 类本地提醒源并生成可解析深链', () {
    final items = <BridgeLocalReminderItem>[
      _reminder(
        id: 'sch-1',
        source: ReminderSource.schedule,
        channel: ReminderChannel.scheduleExam,
        title: '高等数学',
        location: '主M101',
        rfc3339: '2026-11-16T09:00:00+08:00',
        nav: const BridgeAgendaNavigation(
          feature: BridgeAgendaFeature.schedule,
          term: '20261',
          week: 8,
        ),
      ),
      _reminder(
        id: 'exam-1',
        source: ReminderSource.exam,
        channel: ReminderChannel.scheduleExam,
        title: '线性代数期末考',
        location: '新主楼F201',
        rfc3339: '2026-11-16T10:00:00+08:00',
        nav: const BridgeAgendaNavigation(
          feature: BridgeAgendaFeature.exam,
          term: '20261',
        ),
      ),
      _reminder(
        id: 'custom-1',
        source: ReminderSource.custom,
        channel: ReminderChannel.agendaDdl,
        title: '实验室组会',
        location: '新主楼G849',
        rfc3339: '2026-11-16T11:00:00+08:00',
      ),
      _reminder(
        id: 'spoc-1',
        source: ReminderSource.spoc,
        channel: ReminderChannel.agendaDdl,
        title: '编译原理实验三',
        rfc3339: '2026-11-16T12:00:00+08:00',
        nav: const BridgeAgendaNavigation(
          feature: BridgeAgendaFeature.spoc,
          assignmentId: 'spoc-a3',
        ),
      ),
      _reminder(
        id: 'judge-1',
        source: ReminderSource.judge,
        channel: ReminderChannel.agendaDdl,
        title: '数据结构上机',
        rfc3339: '2026-11-16T13:00:00+08:00',
        nav: const BridgeAgendaNavigation(
          feature: BridgeAgendaFeature.judge,
          courseId: 'c10',
          assignmentId: 'j20',
        ),
      ),
      _reminder(
        id: 'bykc-1',
        source: ReminderSource.bykc,
        channel: ReminderChannel.agendaDdl,
        title: '博雅讲座',
        rfc3339: '2026-11-16T14:00:00+08:00',
        nav: const BridgeAgendaNavigation(
          feature: BridgeAgendaFeature.bykc,
          bykcCourseId: 42,
        ),
      ),
      _reminder(
        id: 'bj-cgyy-1',
        source: ReminderSource.beijingCgyy,
        channel: ReminderChannel.agendaDdl,
        title: '沙河研讨室A',
        rfc3339: '2026-11-16T15:00:00+08:00',
        nav: const BridgeAgendaNavigation(feature: BridgeAgendaFeature.cgyy),
      ),
      _reminder(
        id: 'hz-cgyy-1',
        source: ReminderSource.hangzhouCgyy,
        channel: ReminderChannel.agendaDdl,
        title: '杭州研讨室B',
        rfc3339: '2026-11-16T16:00:00+08:00',
        nav: const BridgeAgendaNavigation(feature: BridgeAgendaFeature.cgyy),
      ),
      _reminder(
        id: 'seat-1',
        source: ReminderSource.libBookBookings,
        channel: ReminderChannel.agendaDdl,
        title: '图书馆座位 A12',
        rfc3339: '2026-11-16T17:00:00+08:00',
      ),
      _reminder(
        id: 'loan-1',
        source: ReminderSource.libraryLoans,
        channel: ReminderChannel.agendaDdl,
        title: '深入理解计算机系统',
        rfc3339: '2026-11-16T18:00:00+08:00',
      ),
      _reminder(
        id: 'ygdk-1',
        source: ReminderSource.ygdk,
        channel: ReminderChannel.agendaDdl,
        title: '阳光打卡',
        rfc3339: '2026-11-16T19:00:00+08:00',
        nav: const BridgeAgendaNavigation(feature: BridgeAgendaFeature.ygdk),
      ),
    ];

    expect(items.map((e) => e.source).toSet(), ReminderSource.values.toSet());

    final payloads = buildLocalReminderPayloads(
      items: items,
      settings: const NotificationSettings(
        enabled: true,
        scheduleLeadMinutes: 15,
        ddlLeadMinutes: 30,
      ),
      accountId: owner,
      now: now,
      maxPending: 64,
      generation: 9,
    );

    expect(payloads, hasLength(11));
    for (final p in payloads) {
      final parsed = parseAppLaunch(p.deepLink, owner: owner);
      expect(parsed, isNotNull, reason: '${p.id} -> ${p.deepLink}');
      expect(parsed!.generation, 9);
    }

    // 校验图书借阅深链指向 utility=libraryLoans，杭州研讨室指向 hangzhouCgyy。
    final loanPayload = payloads.singleWhere((p) => p.id == 'loan-1');
    final loanLaunch =
        parseAppLaunch(loanPayload.deepLink, owner: owner) as UtilityAppLaunch;
    expect(loanLaunch.utility, AppLaunchUtility.libraryLoans);

    final hzPayload = payloads.singleWhere((p) => p.id == 'hz-cgyy-1');
    final hzLaunch =
        parseAppLaunch(hzPayload.deepLink, owner: owner) as FeatureAppLaunch;
    expect(hzLaunch.feature, FeatureId.hangzhouCgyy);

    // 图书馆座位提醒直达“我的预约”分页目标。
    final seatPayload = payloads.singleWhere((p) => p.id == 'seat-1');
    final seatLaunch =
        parseAppLaunch(seatPayload.deepLink, owner: owner) as FeatureAppLaunch;
    expect(seatLaunch.feature, FeatureId.libbook);
    expect(seatLaunch.navigation, isA<OpenLibbookBookingsTarget>());
  });

  test('同渠道 5 分钟同窗合并防刷屏，且跨渠道与超窗不误合并', () {
    final items = [
      _reminder(
        id: 'a1',
        source: ReminderSource.schedule,
        channel: ReminderChannel.scheduleExam,
        title: '高等数学',
        rfc3339: '2026-11-16T09:00:00+08:00',
      ),
      _reminder(
        id: 'a2',
        source: ReminderSource.exam,
        channel: ReminderChannel.scheduleExam,
        title: '英语听力测验',
        rfc3339: '2026-11-16T09:04:00+08:00',
      ),
      // 同一时间段但属于 agenda_ddl 渠道，不应与 schedule_exam 合并。
      _reminder(
        id: 'b1',
        source: ReminderSource.spoc,
        channel: ReminderChannel.agendaDdl,
        title: '作业一',
        rfc3339: '2026-11-16T09:15:00+08:00',
      ),
      // 超出 5 分钟窗口，不合并。
      _reminder(
        id: 'a3',
        source: ReminderSource.schedule,
        channel: ReminderChannel.scheduleExam,
        title: '大学物理',
        rfc3339: '2026-11-16T09:10:00+08:00',
      ),
    ];

    final payloads = buildLocalReminderPayloads(
      items: items,
      settings: const NotificationSettings(
        enabled: true,
        scheduleLeadMinutes: 15,
        ddlLeadMinutes: 30,
      ),
      accountId: owner,
      now: now,
      maxPending: 64,
    );

    expect(payloads, hasLength(3));
    final grouped = payloads.singleWhere((p) => p.id.startsWith('group:'));
    expect(grouped.channel, NotificationChannelId.scheduleExam);
    expect(grouped.title, contains('2 项即将开始'));
    expect(grouped.body, contains('高等数学'));
    expect(grouped.body, contains('英语听力测验'));
    expect(parseAppLaunch(grouped.deepLink, owner: owner), isNotNull);
  });

  test('Top-64（iOS/Android）与 Top-30（OHOS）按触发时间滚动裁剪，并丢弃过去时间', () {
    final items = <BridgeLocalReminderItem>[
      // 过去提醒（fireAt = 07:55 < 08:00），应丢弃。
      _reminder(
        id: 'past',
        source: ReminderSource.schedule,
        channel: ReminderChannel.scheduleExam,
        title: '已过时课程',
        rfc3339: '2026-11-16T08:10:00+08:00',
      ),
      for (var i = 0; i < 80; i++)
        _reminder(
          id: 'item-${i.toString().padLeft(3, '0')}',
          source: ReminderSource.schedule,
          channel: ReminderChannel.scheduleExam,
          title: '课程 $i',
          // 间隔 10 分钟，避免被 5 分钟同窗合并。
          rfc3339: now
              .add(Duration(minutes: 60 + i * 10))
              .toUtc()
              .toIso8601String(),
        ),
    ];

    final iosPayloads = buildLocalReminderPayloads(
      items: items,
      settings: const NotificationSettings(enabled: true),
      accountId: owner,
      now: now,
      maxPending: notificationPlatformPendingLimit('ios'),
    );
    expect(iosPayloads, hasLength(64));
    expect(iosPayloads.first.id, 'item-000');
    expect(iosPayloads.last.id, 'item-063');

    final ohosPayloads = buildLocalReminderPayloads(
      items: items,
      settings: const NotificationSettings(enabled: true),
      accountId: owner,
      now: now,
      maxPending: notificationPlatformPendingLimit('ohos'),
    );
    expect(ohosPayloads, hasLength(30));
    expect(ohosPayloads.first.id, 'item-000');
    expect(ohosPayloads.last.id, 'item-029');
  });

  test('MethodChannelNotificationGateway 读取平台能力并解析布尔和字典调度结果', () async {
    for (final os in ['macos', 'linux', 'windows']) {
      expect(platformNotificationGateway(os), isNull);
    }
    for (final os in ['ios', 'android', 'ohos']) {
      expect(platformNotificationGateway(os), isNotNull);
    }

    const channel = MethodChannel('cn.edu.buaa.ubaa/notifications');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Object result = false;
    Object? localSyncResult;
    messenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'getCapabilities' => {
          'supported': true,
          'permissionStatus': 'granted',
          'canScheduleLocal': true,
          'supportsAgentReminder': true,
          'supportsBackgroundPoll': true,
        },
        'requestPermission' => true,
        'syncBackgroundGrant' => result,
        'syncLocalReminders' => localSyncResult,
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const gateway = MethodChannelNotificationGateway();
    final caps = await gateway.getCapabilities();
    expect(caps.supported, isTrue);
    expect(caps.permissionStatus, NotificationPermissionStatus.granted);
    expect(caps.canScheduleLocal, isTrue);
    expect(caps.supportsAgentReminder, isTrue);
    expect(caps.supportsBackgroundPoll, isTrue);

    final sampleItems = [
      for (var i = 0; i < 3; i++)
        LocalReminderPayload(
          id: 'item-$i',
          channel: NotificationChannelId.scheduleExam,
          title: '课程 $i',
          body: '教室',
          fireAtMs: 1800000000000 + i * 60000,
          deepLink: 'ubaa://schedule',
        ),
    ];
    localSyncResult = null;
    expect(
      await gateway.syncLocalReminders(accountId: owner, items: sampleItems),
      3,
    );
    localSyncResult = 2;
    expect(
      await gateway.syncLocalReminders(accountId: owner, items: sampleItems),
      2,
    );

    Future<bool> schedule() => gateway.syncBackgroundGrant(
      accountId: owner,
      configDir: '/tmp/ubaa',
      grantJson: '{}',
      enabled: true,
      intervalMinutes: 30,
    );
    expect(await schedule(), isFalse);
    result = {'scheduled': true};
    expect(await schedule(), isTrue);
    result = {'scheduled': false};
    expect(await schedule(), isFalse);
  });

  test('三端真实 NotificationCapabilities 能力矩阵与防双响/CalendarKit 降级判定', () {
    const enabled = NotificationSettings(enabled: true);
    // Android / iOS / OHOS（含代理提醒 ACL）在 Phase 5 的真实能力返回（supportsBackgroundPoll: false）。
    const mobileNativeCaps = NotificationCapabilities(
      supported: true,
      permissionStatus: NotificationPermissionStatus.granted,
      canScheduleLocal: true,
      supportsAgentReminder: true,
      supportsBackgroundPoll: false,
    );
    expect(mobileNativeCaps.nativeLocalSchedulingActive, isTrue);
    expect(mobileNativeCaps.needsCalendarKitFallback, isFalse);
    expect(
      computeSystemCalendarReminderPolicy(
        settings: enabled,
        capabilities: mobileNativeCaps,
      ),
      SystemCalendarReminderPolicy.none,
    );

    // OHOS 无代理提醒 ACL 真实返回。
    const ohosNoAclCaps = NotificationCapabilities(
      supported: true,
      permissionStatus: NotificationPermissionStatus.granted,
      canScheduleLocal: false,
      supportsAgentReminder: false,
      supportsBackgroundPoll: false,
    );
    expect(ohosNoAclCaps.nativeLocalSchedulingActive, isFalse);
    expect(ohosNoAclCaps.needsCalendarKitFallback, isTrue);
    final fallbackPolicy = computeSystemCalendarReminderPolicy(
      settings: enabled,
      capabilities: ohosNoAclCaps,
    );
    expect(fallbackPolicy.scheduleExamMinutes, 15);
    expect(fallbackPolicy.agendaDdlMinutes, 30);

    // 桌面端不支持。
    expect(
      NotificationCapabilities.unsupported.nativeLocalSchedulingActive,
      isFalse,
    );
    expect(
      NotificationCapabilities.unsupported.needsCalendarKitFallback,
      isFalse,
    );
    expect(
      computeSystemCalendarReminderPolicy(
        settings: enabled,
        capabilities: NotificationCapabilities.unsupported,
      ),
      SystemCalendarReminderPolicy.none,
    );

    // 未获得系统通知权限时不得误报本地定时提醒已激活，也不抑制系统日历防双响判定。
    for (final status in [
      NotificationPermissionStatus.denied,
      NotificationPermissionStatus.notDetermined,
    ]) {
      final ungranted = NotificationCapabilities(
        supported: true,
        permissionStatus: status,
        canScheduleLocal: true,
        supportsAgentReminder: true,
        supportsBackgroundPoll: true,
      );
      expect(ungranted.nativeLocalSchedulingActive, isFalse);
      expect(
        computeSystemCalendarReminderPolicy(
          settings: enabled,
          capabilities: NotificationCapabilities(
            supported: true,
            permissionStatus: status,
            canScheduleLocal: false,
            supportsAgentReminder: false,
            supportsBackgroundPoll: true,
          ),
        ),
        SystemCalendarReminderPolicy.none,
      );
    }
  });

  test('NotificationSettings 默认全开、保留显式 false 并校验 5–60 提前量边界', () {
    const defaults = NotificationSettings();
    expect(defaults.enabled, isTrue);
    expect(defaults.scheduleExamEnabled, isTrue);
    expect(defaults.agendaDdlEnabled, isTrue);
    expect(defaults.mailEnabled, isTrue);
    expect(defaults.dormitoryEnabled, isTrue);
    expect(defaults.ssoUpdatesEnabled, isTrue);
    expect(defaults.dormitoryLowThreshold, 20.0);
    expect(defaults.scheduleLeadMinutes, 15);
    expect(defaults.ddlLeadMinutes, 30);

    // 缺失键回退全开默认值。
    final fromEmpty = NotificationSettings.fromJson(<String, Object?>{});
    expect(fromEmpty, defaults);

    // 已显式落盘的 false 必须保持 false。
    final explicitFalse = NotificationSettings.fromJson(<String, Object?>{
      'enabled': false,
      'scheduleExamEnabled': false,
      'agendaDdlEnabled': false,
      'mailEnabled': false,
      'dormitoryEnabled': false,
      'ssoUpdatesEnabled': false,
    });
    expect(explicitFalse.enabled, isFalse);
    expect(explicitFalse.scheduleExamEnabled, isFalse);
    expect(explicitFalse.agendaDdlEnabled, isFalse);
    expect(explicitFalse.mailEnabled, isFalse);
    expect(explicitFalse.dormitoryEnabled, isFalse);
    expect(explicitFalse.ssoUpdatesEnabled, isFalse);

    // 合法整数（5 / 12 / 45 / 60）保留，非法或越界值（4 / 61 / 非整数）回退默认值。
    final validLeads = NotificationSettings.fromJson(<String, Object?>{
      'scheduleLeadMinutes': 5,
      'ddlLeadMinutes': 60,
    });
    expect(validLeads.scheduleLeadMinutes, 5);
    expect(validLeads.ddlLeadMinutes, 60);

    final midLeads = NotificationSettings.fromJson(<String, Object?>{
      'scheduleLeadMinutes': 12,
      'ddlLeadMinutes': 45,
    });
    expect(midLeads.scheduleLeadMinutes, 12);
    expect(midLeads.ddlLeadMinutes, 45);

    final invalidLow = NotificationSettings.fromJson(<String, Object?>{
      'scheduleLeadMinutes': 4,
      'ddlLeadMinutes': 4,
    });
    expect(invalidLow.scheduleLeadMinutes, 15);
    expect(invalidLow.ddlLeadMinutes, 30);

    final invalidHigh = NotificationSettings.fromJson(<String, Object?>{
      'scheduleLeadMinutes': 61,
      'ddlLeadMinutes': 61,
    });
    expect(invalidHigh.scheduleLeadMinutes, 15);
    expect(invalidHigh.ddlLeadMinutes, 30);

    final invalidType = NotificationSettings.fromJson(<String, Object?>{
      'scheduleLeadMinutes': 12.5,
      'ddlLeadMinutes': '30',
    });
    expect(invalidType.scheduleLeadMinutes, 15);
    expect(invalidType.ddlLeadMinutes, 30);
  });
}
