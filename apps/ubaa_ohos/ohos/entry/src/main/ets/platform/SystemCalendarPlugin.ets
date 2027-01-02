import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { calendarManager } from '@kit.CalendarKit';

const CHANNEL_NAME = 'cn.edu.buaa.ubaa/system-calendar';
const CALENDAR_PERMISSIONS: Array<Permissions> = [
  'ohos.permission.READ_CALENDAR',
  'ohos.permission.WRITE_CALENDAR',
];

export default class SystemCalendarPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private context: common.UIAbilityContext;
  private deniedInSession: boolean = false;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  getUniqueClassName(): string {
    return 'SystemCalendarPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    const args: Map<string, Object> = call.args
      ? (call.args as Map<string, Object>)
      : new Map<string, Object>();
    switch (call.method) {
      case 'permissionStatus':
        this.handlePermissionStatus(result);
        return;
      case 'requestPermission':
        this.handleRequestPermission(result);
        return;
      case 'openAppSettings':
        this.handleOpenAppSettings(result);
        return;
      case 'listCalendars':
        this.handleListCalendars(result);
        return;
      case 'createCalendar':
        this.handleCreateCalendar(args, result);
        return;
      case 'deleteCalendar':
        this.handleDeleteCalendar(args, result);
        return;
      case 'listEvents':
        this.handleListEvents(args, result);
        return;
      case 'createEvent':
        this.handleCreateEvent(args, result);
        return;
      case 'updateEvent':
        this.handleUpdateEvent(args, result);
        return;
      case 'deleteEvent':
        this.handleDeleteEvent(args, result);
        return;
      default:
        result.notImplemented();
        return;
    }
  }

  private async hasCalendarPermissions(): Promise<boolean> {
    const info = await bundleManager.getBundleInfoForSelf(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
    );
    const tokenId = info.appInfo.accessTokenId;
    const atManager = abilityAccessCtrl.createAtManager();
    for (const permission of CALENDAR_PERMISSIONS) {
      const status = await atManager.checkAccessToken(tokenId, permission);
      if (status !== abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        return false;
      }
    }
    return true;
  }

  private async handlePermissionStatus(result: MethodResult): Promise<void> {
    try {
      const granted = await this.hasCalendarPermissions();
      if (granted) {
        this.deniedInSession = false;
        result.success('granted');
      } else {
        result.success(this.deniedInSession ? 'denied' : 'notDetermined');
      }
    } catch (_) {
      result.error('permission_check_failed', '无法检查系统日历权限', null);
    }
  }

  private async handleRequestPermission(result: MethodResult): Promise<void> {
    try {
      if (await this.hasCalendarPermissions()) {
        this.deniedInSession = false;
        result.success('granted');
        return;
      }
      const atManager = abilityAccessCtrl.createAtManager();
      const response = await atManager.requestPermissionsFromUser(this.context, CALENDAR_PERMISSIONS);
      const granted =
        response.authResults.length === CALENDAR_PERMISSIONS.length &&
        response.authResults.every(
          (status: number) => status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED,
        );
      this.deniedInSession = !granted;
      result.success(granted ? 'granted' : 'denied');
    } catch (_) {
      result.error('permission_request_failed', '无法申请系统日历权限', null);
    }
  }

  private async handleOpenAppSettings(result: MethodResult): Promise<void> {
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      await atManager.requestPermissionOnSetting(this.context, CALENDAR_PERMISSIONS);
      result.success(null);
    } catch (_) {
      result.error('open_settings_failed', '无法打开系统日历权限设置', null);
    }
  }

  private getManager(): calendarManager.CalendarManager {
    return calendarManager.getCalendarManager(this.context);
  }

  private async findCalendarById(calendarId: string): Promise<calendarManager.Calendar | null> {
    const calendars = await this.getManager().getAllCalendars();
    for (const calendar of calendars) {
      if (String(calendar.id) === calendarId) {
        return calendar;
      }
    }
    return null;
  }

  private async handleListCalendars(result: MethodResult): Promise<void> {
    try {
      const calendars = await this.getManager().getAllCalendars();
      const items: Array<Map<string, Object | null>> = [];
      for (const calendar of calendars) {
        const account = calendar.getAccount();
        const entry = new Map<string, Object | null>();
        entry.set('id', String(calendar.id));
        entry.set('name', account.displayName ?? account.name);
        entry.set('accountName', account.name);
        entry.set('readOnly', false);
        items.push(entry);
      }
      result.success(items);
    } catch (_) {
      result.error('list_calendars_failed', '无法读取系统日历列表', null);
    }
  }

  private async handleCreateCalendar(args: Map<string, Object>, result: MethodResult): Promise<void> {
    try {
      const name = args.get('name');
      const accountName = args.get('accountName');
      const colorHex = args.get('colorHex');
      if (typeof name !== 'string' || name.trim().length === 0 ||
        typeof accountName !== 'string' || accountName.trim().length === 0) {
        result.error('invalid_arguments', '系统日历名称不可用', null);
        return;
      }
      const account: calendarManager.CalendarAccount = {
        name: accountName,
        type: calendarManager.CalendarType.LOCAL,
        displayName: name,
      };
      const calendar = await this.getManager().createCalendar(account);
      const parsedColor = typeof colorHex === 'string' ? this.parseColorHex(colorHex) : null;
      const config: calendarManager.CalendarConfig = parsedColor !== null
        ? { enableReminder: true, color: parsedColor }
        : { enableReminder: true };
      try {
        await calendar.setConfig(config);
      } catch (_) {
        // 提醒与配色设置失败不阻断日历创建。
      }
      result.success(String(calendar.id));
    } catch (_) {
      result.error('create_calendar_failed', '无法创建系统日历', null);
    }
  }

  private async handleDeleteCalendar(args: Map<string, Object>, result: MethodResult): Promise<void> {
    try {
      const calendarId = args.get('calendarId');
      if (typeof calendarId !== 'string' || calendarId.length === 0) {
        result.error('invalid_arguments', '日历标识不可用', null);
        return;
      }
      const target = await this.findCalendarById(calendarId);
      if (target !== null) {
        await this.getManager().deleteCalendar(target);
      }
      result.success(null);
    } catch (_) {
      result.error('delete_calendar_failed', '无法删除系统日历', null);
    }
  }

  private async handleListEvents(args: Map<string, Object>, result: MethodResult): Promise<void> {
    try {
      const calendarId = args.get('calendarId');
      const startMs = args.get('startMs');
      const endMs = args.get('endMs');
      if (typeof calendarId !== 'string' || typeof startMs !== 'number' || typeof endMs !== 'number') {
        result.error('invalid_arguments', '查询事件参数无效', null);
        return;
      }
      const calendar = await this.findCalendarById(calendarId);
      if (calendar === null) {
        result.success([]);
        return;
      }
      const filter = calendarManager.EventFilter.filterByTime(startMs, endMs);
      const events = await calendar.getEvents(filter);
      const items: Array<Map<string, Object | null>> = [];
      for (const event of events) {
        if (event.id === undefined) {
          continue;
        }
        const entry = new Map<string, Object | null>();
        entry.set('eventId', String(event.id));
        entry.set('title', event.title ?? '');
        entry.set('startMs', event.startTime);
        entry.set('endMs', event.endTime);
        entry.set('isAllDay', event.isAllDay === true);
        entry.set('location', event.location?.location ?? null);
        entry.set('description', event.description ?? null);
        const reminderMinutes =
          Array.isArray(event.reminderTime) &&
          event.reminderTime.length > 0 &&
          typeof event.reminderTime[0] === 'number'
            ? event.reminderTime[0]
            : null;
        entry.set('reminderMinutes', reminderMinutes);
        items.push(entry);
      }
      result.success(items);
    } catch (_) {
      result.error('list_events_failed', '无法读取系统日历事件', null);
    }
  }

  private buildEventPayload(args: Map<string, Object>, eventId?: number): calendarManager.Event | null {
    const title = args.get('title');
    const startMs = args.get('startMs');
    const endMs = args.get('endMs');
    const isAllDay = args.get('isAllDay') === true;
    const location = args.get('location');
    const description = args.get('description');
    const timeZone = args.get('timeZone');
    if (typeof title !== 'string' || title.trim().length === 0 ||
      typeof startMs !== 'number' || typeof endMs !== 'number') {
      return null;
    }
    const minutes = args.get('reminderMinutes');
    if (minutes !== null && minutes !== undefined &&
      (typeof minutes !== 'number' || !Number.isInteger(minutes) || minutes < 0)) {
      return null;
    }
    const event: calendarManager.Event = {
      reminderTime: typeof minutes === 'number' ? [minutes] : [],
      type: calendarManager.EventType.NORMAL,
      title: title,
      startTime: startMs,
      endTime: endMs,
      isAllDay: isAllDay,
    };
    if (eventId !== undefined) {
      event.id = eventId;
    }
    if (typeof location === 'string' && location.length > 0) {
      event.location = { location: location };
    }
    if (typeof description === 'string' && description.length > 0) {
      event.description = description;
    }
    if (!isAllDay && typeof timeZone === 'string' && timeZone.length > 0) {
      event.timeZone = timeZone;
    }
    return event;
  }

  private async handleCreateEvent(args: Map<string, Object>, result: MethodResult): Promise<void> {
    try {
      const calendarId = args.get('calendarId');
      const event = this.buildEventPayload(args);
      if (typeof calendarId !== 'string' || event === null) {
        result.error('invalid_arguments', '日程参数无效', null);
        return;
      }
      const calendar = await this.findCalendarById(calendarId);
      if (calendar === null) {
        result.error('calendar_not_found', '找不到目标系统日历', null);
        return;
      }
      const eventId = await calendar.addEvent(event);
      result.success(String(eventId));
    } catch (_) {
      result.error('create_event_failed', '无法写入系统日历事件', null);
    }
  }

  private async handleUpdateEvent(args: Map<string, Object>, result: MethodResult): Promise<void> {
    try {
      const calendarId = args.get('calendarId');
      const rawEventId = args.get('eventId');
      const numericId = typeof rawEventId === 'string' ? Number(rawEventId) : NaN;
      const event = this.buildEventPayload(args, Number.isFinite(numericId) ? numericId : undefined);
      if (typeof calendarId !== 'string' || !Number.isFinite(numericId) || event === null) {
        result.error('invalid_arguments', '更新日程参数无效', null);
        return;
      }
      const calendar = await this.findCalendarById(calendarId);
      if (calendar === null) {
        result.error('calendar_not_found', '找不到目标系统日历', null);
        return;
      }
      await calendar.updateEvent(event);
      result.success(null);
    } catch (_) {
      result.error('update_event_failed', '无法更新系统日历事件', null);
    }
  }

  private async handleDeleteEvent(args: Map<string, Object>, result: MethodResult): Promise<void> {
    try {
      const calendarId = args.get('calendarId');
      const rawEventId = args.get('eventId');
      const numericId = typeof rawEventId === 'string' ? Number(rawEventId) : NaN;
      if (typeof calendarId !== 'string' || !Number.isFinite(numericId)) {
        result.error('invalid_arguments', '删除日程参数无效', null);
        return;
      }
      const calendar = await this.findCalendarById(calendarId);
      if (calendar !== null) {
        await calendar.deleteEvent(numericId);
      }
      result.success(null);
    } catch (_) {
      result.error('delete_event_failed', '无法删除系统日历事件', null);
    }
  }

  private parseColorHex(hex: string): number | null {
    const normalized = hex.startsWith('#') ? hex.slice(1) : hex;
    if (!/^[0-9a-fA-F]{6}$/.test(normalized)) {
      return null;
    }
    return Number.parseInt(`ff${normalized}`, 16);
  }
}
