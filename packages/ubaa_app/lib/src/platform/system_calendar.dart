import 'dart:io';

import 'package:device_calendar_plus/device_calendar_plus.dart' as dcp;
import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';

const _campusTimeZone = 'Asia/Shanghai';

/// Android 与 iOS 复用 `device_calendar_plus` 官方插件访问系统日历。
final class DeviceCalendarPlusGateway implements SystemCalendarGateway {
  DeviceCalendarPlusGateway([dcp.DeviceCalendar? plugin])
    : _plugin = plugin ?? dcp.DeviceCalendar.instance;

  final dcp.DeviceCalendar _plugin;

  static SystemCalendarPermissionStatus _mapPermission(
    dcp.CalendarPermissionStatus status,
  ) => switch (status) {
    dcp.CalendarPermissionStatus.granted =>
      SystemCalendarPermissionStatus.granted,
    dcp.CalendarPermissionStatus.notDetermined =>
      SystemCalendarPermissionStatus.notDetermined,
    dcp.CalendarPermissionStatus.denied ||
    dcp.CalendarPermissionStatus.writeOnly =>
      SystemCalendarPermissionStatus.denied,
    dcp.CalendarPermissionStatus.restricted =>
      SystemCalendarPermissionStatus.restricted,
  };

  @override
  Future<SystemCalendarPermissionStatus> permissionStatus() async =>
      _mapPermission(await _plugin.hasPermissions());

  @override
  Future<SystemCalendarPermissionStatus> requestPermission() async =>
      _mapPermission(
        await _plugin.requestPermissions(level: dcp.CalendarAccessLevel.full),
      );

  @override
  Future<void> openAppSettings() => _plugin.openAppSettings();

  @override
  Future<List<SystemCalendarInfo>> listCalendars() async {
    final calendars = await _plugin.listCalendars();
    return calendars
        .map(
          (c) => SystemCalendarInfo(
            id: c.id,
            name: c.name,
            accountName: c.accountName,
            readOnly: c.readOnly,
          ),
        )
        .toList();
  }

  @override
  Future<String> createCalendar({
    required String name,
    required String accountName,
    String? colorHex,
  }) => _plugin.createCalendar(
    name: name,
    colorHex: colorHex,
    android: dcp.CalendarOptionsAndroid(accountName: accountName),
  );

  @override
  Future<void> deleteCalendar(String calendarId) =>
      _plugin.deleteCalendar(calendarId);

  @override
  Future<List<SystemCalendarExistingEvent>> listEvents(
    String calendarId,
    DateTime start,
    DateTime end,
  ) async {
    final events = await _plugin.listEvents(
      start,
      end,
      calendarIds: [calendarId],
    );
    return events
        .map(
          (e) => SystemCalendarExistingEvent(
            eventId: e.instanceId,
            title: e.title,
            start: e.startDate,
            end: e.endDate,
            isAllDay: e.isAllDay,
            location: e.location,
            description: e.description,
            reminderMinutes: (e.reminders != null && e.reminders!.isNotEmpty)
                ? e.reminders!.first.inMinutes
                : null,
          ),
        )
        .toList();
  }

  @override
  Future<String> createEvent(
    String calendarId,
    SystemCalendarEventDraft event,
  ) => _plugin.createEvent(
    calendarId: calendarId,
    title: event.title,
    startDate: event.start,
    endDate: event.end,
    isAllDay: event.isAllDay,
    location: event.location,
    description: event.description,
    timeZone: event.isAllDay ? null : _campusTimeZone,
    reminders: event.reminderMinutes == null
        ? null
        : [Duration(minutes: event.reminderMinutes!)],
  );

  @override
  Future<void> updateEvent(
    String calendarId,
    String eventId,
    SystemCalendarEventDraft event,
  ) => _plugin.updateEvent(
    instanceId: eventId,
    title: event.title,
    startDate: event.start,
    endDate: event.end,
    isAllDay: event.isAllDay,
    location: event.location == null
        ? const dcp.Patch.clear()
        : dcp.Patch.set(event.location!),
    description: event.description == null
        ? const dcp.Patch.clear()
        : dcp.Patch.set(event.description!),
    timeZone: event.isAllDay ? null : _campusTimeZone,
    reminders: event.reminderMinutes == null
        ? const dcp.Patch.clear()
        : dcp.Patch.set([Duration(minutes: event.reminderMinutes!)]),
  );

  @override
  Future<void> deleteEvent(String calendarId, String eventId) =>
      _plugin.deleteEvent(instanceId: eventId);
}

/// HarmonyOS 通过薄原生通道对接 `@kit.CalendarKit`。
final class OhosSystemCalendarGateway implements SystemCalendarGateway {
  const OhosSystemCalendarGateway([MethodChannel? channel])
    : _channel = channel ?? _defaultChannel;

  static const _defaultChannel = MethodChannel(
    'cn.edu.buaa.ubaa/system-calendar',
  );
  final MethodChannel _channel;

  static SystemCalendarPermissionStatus _parsePermission(String? raw) =>
      switch (raw) {
        'granted' => SystemCalendarPermissionStatus.granted,
        'notDetermined' => SystemCalendarPermissionStatus.notDetermined,
        'denied' => SystemCalendarPermissionStatus.denied,
        'restricted' => SystemCalendarPermissionStatus.restricted,
        _ => SystemCalendarPermissionStatus.unsupported,
      };

  static Map<String, Object?> _encodeEvent(
    String calendarId,
    SystemCalendarEventDraft event, {
    String? eventId,
  }) => {
    'calendarId': calendarId,
    'eventId': ?eventId,
    'title': event.title,
    'startMs': event.start.millisecondsSinceEpoch,
    'endMs': event.end.millisecondsSinceEpoch,
    'isAllDay': event.isAllDay,
    'location': event.location,
    'description': event.description,
    'timeZone': event.isAllDay ? null : _campusTimeZone,
    'reminderMinutes': event.reminderMinutes,
  };

  @override
  Future<SystemCalendarPermissionStatus> permissionStatus() async {
    try {
      return _parsePermission(
        await _channel.invokeMethod<String>('permissionStatus'),
      );
    } on MissingPluginException {
      return SystemCalendarPermissionStatus.unsupported;
    }
  }

  @override
  Future<SystemCalendarPermissionStatus> requestPermission() async {
    try {
      return _parsePermission(
        await _channel.invokeMethod<String>('requestPermission'),
      );
    } on MissingPluginException {
      return SystemCalendarPermissionStatus.unsupported;
    }
  }

  @override
  Future<void> openAppSettings() async {
    try {
      await _channel.invokeMethod<void>('openAppSettings');
    } on MissingPluginException {
      // 忽略缺失通道。
    }
  }

  @override
  Future<List<SystemCalendarInfo>> listCalendars() async {
    final raw = await _channel.invokeListMethod<Object?>('listCalendars');
    if (raw == null) return const [];
    final list = <SystemCalendarInfo>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final id = item['id']?.toString();
      final name = item['name']?.toString();
      if (id == null || id.isEmpty || name == null) continue;
      list.add(
        SystemCalendarInfo(
          id: id,
          name: name,
          accountName: item['accountName']?.toString(),
          readOnly: item['readOnly'] == true,
        ),
      );
    }
    return list;
  }

  @override
  Future<String> createCalendar({
    required String name,
    required String accountName,
    String? colorHex,
  }) async {
    final id = await _channel.invokeMethod<String>('createCalendar', {
      'name': name,
      'accountName': accountName,
      'colorHex': colorHex,
    });
    if (id == null || id.isEmpty) {
      throw PlatformException(
        code: 'calendar_create_failed',
        message: '未能创建系统日历',
      );
    }
    return id;
  }

  @override
  Future<void> deleteCalendar(String calendarId) =>
      _channel.invokeMethod<void>('deleteCalendar', {'calendarId': calendarId});

  @override
  Future<List<SystemCalendarExistingEvent>> listEvents(
    String calendarId,
    DateTime start,
    DateTime end,
  ) async {
    final raw = await _channel.invokeListMethod<Object?>('listEvents', {
      'calendarId': calendarId,
      'startMs': start.millisecondsSinceEpoch,
      'endMs': end.millisecondsSinceEpoch,
    });
    if (raw == null) return const [];
    final events = <SystemCalendarExistingEvent>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final id = item['eventId']?.toString();
      final title = item['title']?.toString();
      final startMs = item['startMs'];
      final endMs = item['endMs'];
      if (id == null ||
          id.isEmpty ||
          title == null ||
          startMs is! int ||
          endMs is! int) {
        continue;
      }
      final isAllDay = item['isAllDay'] == true;
      final startDate = DateTime.fromMillisecondsSinceEpoch(startMs);
      final endDate = DateTime.fromMillisecondsSinceEpoch(endMs);
      final rawReminder = item['reminderMinutes'];
      final reminderMinutes = rawReminder is int ? rawReminder : null;
      events.add(
        SystemCalendarExistingEvent(
          eventId: id,
          title: title,
          start: isAllDay
              ? DateTime(startDate.year, startDate.month, startDate.day)
              : startDate,
          end: isAllDay
              ? DateTime(endDate.year, endDate.month, endDate.day)
              : endDate,
          isAllDay: isAllDay,
          location: item['location']?.toString(),
          description: item['description']?.toString(),
          reminderMinutes: reminderMinutes,
        ),
      );
    }
    return events;
  }

  @override
  Future<String> createEvent(
    String calendarId,
    SystemCalendarEventDraft event,
  ) async {
    final id = await _channel.invokeMethod<String>(
      'createEvent',
      _encodeEvent(calendarId, event),
    );
    if (id == null || id.isEmpty) {
      throw PlatformException(
        code: 'event_create_failed',
        message: '未能写入系统日历日程',
      );
    }
    return id;
  }

  @override
  Future<void> updateEvent(
    String calendarId,
    String eventId,
    SystemCalendarEventDraft event,
  ) => _channel.invokeMethod<void>(
    'updateEvent',
    _encodeEvent(calendarId, event, eventId: eventId),
  );

  @override
  Future<void> deleteEvent(String calendarId, String eventId) =>
      _channel.invokeMethod<void>('deleteEvent', {
        'calendarId': calendarId,
        'eventId': eventId,
      });
}

/// 当前移动平台的系统日历网关；桌面端返回 null。
SystemCalendarGateway? platformSystemCalendarGateway([String? os]) =>
    switch (os ?? Platform.operatingSystem) {
      'android' || 'ios' => DeviceCalendarPlusGateway(),
      'ohos' => const OhosSystemCalendarGateway(),
      _ => null,
    };
