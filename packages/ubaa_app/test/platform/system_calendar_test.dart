import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('仅移动端平台暴露系统日历网关，桌面端返回 null', () {
    expect(
      platformSystemCalendarGateway('android'),
      isA<DeviceCalendarPlusGateway>(),
    );
    expect(
      platformSystemCalendarGateway('ios'),
      isA<DeviceCalendarPlusGateway>(),
    );
    expect(
      platformSystemCalendarGateway('ohos'),
      isA<OhosSystemCalendarGateway>(),
    );
    expect(platformSystemCalendarGateway('macos'), isNull);
    expect(platformSystemCalendarGateway('windows'), isNull);
    expect(platformSystemCalendarGateway('linux'), isNull);
  });

  test('系统日历偏好按账号隔离保存、迁移与清除', () async {
    final values = MemoryPreferenceValues();
    final store = PreferencesSystemCalendarSyncStore(
      scope: 'test',
      values: values,
    );
    expect(await store.read('a1'), const SystemCalendarSyncSettings());

    final saved = const SystemCalendarSyncSettings(
      enabled: true,
      sources: {SystemCalendarSource.schedule, SystemCalendarSource.exam},
      includeCompleted: true,
      calendarId: 'cal-42',
    );
    await store.write('a1', saved);
    expect(await store.read('a1'), saved);
    expect(await store.read('a2'), const SystemCalendarSyncSettings());

    expect(await store.migrateAccount('a1', 'a1-canonical'), isTrue);
    expect(await store.read('a1-canonical'), saved);

    await store.clearAccount('a1-canonical');
    expect(
      await store.read('a1-canonical'),
      const SystemCalendarSyncSettings(),
    );
  });

  test('HarmonyOS 网关通过 MethodChannel 完成权限与日历读写', () async {
    const channel = MethodChannel('cn.edu.buaa.ubaa/system-calendar');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'permissionStatus' => 'notDetermined',
        'requestPermission' => 'granted',
        'createCalendar' => '99',
        'listCalendars' => [
          {
            'id': '99',
            'name': 'UBAA 日程',
            'accountName': 'UBAA',
            'readOnly': false,
          },
        ],
        'createEvent' => '101',
        'listEvents' => [
          {
            'eventId': '101',
            'title': '大学物理',
            'startMs': DateTime(2026, 11, 2, 8).millisecondsSinceEpoch,
            'endMs': DateTime(2026, 11, 2, 9, 35).millisecondsSinceEpoch,
            'isAllDay': false,
            'location': '主M202',
            'description': '[UBAA#0123456789abcdef]',
          },
        ],
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const gateway = OhosSystemCalendarGateway();
    expect(
      await gateway.permissionStatus(),
      SystemCalendarPermissionStatus.notDetermined,
    );
    expect(
      await gateway.requestPermission(),
      SystemCalendarPermissionStatus.granted,
    );
    final calId = await gateway.createCalendar(
      name: 'UBAA 日程',
      accountName: 'UBAA',
      colorHex: '#1A56DB',
    );
    expect(calId, '99');
    final calendars = await gateway.listCalendars();
    expect(calendars.single.name, 'UBAA 日程');

    final draft = SystemCalendarEventDraft(
      syncTag: '0123456789abcdef',
      title: '大学物理',
      start: DateTime(2026, 11, 2, 8),
      end: DateTime(2026, 11, 2, 9, 35),
      isAllDay: false,
      location: '主M202',
      description: '[UBAA#0123456789abcdef]',
    );
    expect(await gateway.createEvent(calId, draft), '101');
    final events = await gateway.listEvents(
      calId,
      DateTime(2026, 11, 1),
      DateTime(2026, 11, 10),
    );
    expect(events.single.title, '大学物理');
    expect(events.single.location, '主M202');

    await gateway.updateEvent(calId, '101', draft);
    await gateway.deleteEvent(calId, '101');
    await gateway.deleteCalendar(calId);
    expect(calls.map((c) => c.method), [
      'permissionStatus',
      'requestPermission',
      'createCalendar',
      'listCalendars',
      'createEvent',
      'listEvents',
      'updateEvent',
      'deleteEvent',
      'deleteCalendar',
    ]);
  });
}
