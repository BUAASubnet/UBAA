import { abilityAccessCtrl, common, wantAgent } from '@kit.AbilityKit';
import { reminderAgentManager } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';

function supportsAgentReminder(context: common.Context): boolean {
  try {
    const tokenId = context.applicationInfo.accessTokenId;
    const status = abilityAccessCtrl.createAtManager()
      .checkAccessTokenSync(tokenId, 'ohos.permission.PUBLISH_AGENT_REMINDER');
    return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
  } catch (_) {
    return false;
  }
}

function text(item: Map<string, Object>, key: string): string {
  const value = item.get(key);
  if (typeof value !== 'string') throw new Error('通知参数无效');
  return value;
}

function fireAt(item: Map<string, Object>): number {
  if (!(item instanceof Map)) throw new Error('通知参数无效');
  const value = item.get('fireAtMs');
  if (typeof value !== 'number' || !Number.isFinite(value)) throw new Error('通知时间无效');
  return value;
}

function slotTypeForChannel(item: Map<string, Object>): notificationManager.SlotType {
  const channel = text(item, 'channel');
  if (channel === 'schedule_exam' || channel === 'agenda_ddl') {
    return notificationManager.SlotType.SOCIAL_COMMUNICATION;
  }
  if (channel === 'mail' || channel === 'campus_updates') {
    return notificationManager.SlotType.SERVICE_INFORMATION;
  }
  throw new Error('通知通道无效');
}

function requestCodeForId(id: string): number {
  let hash = 0;
  for (let i = 0; i < id.length; i++) {
    hash = ((hash * 31) + id.charCodeAt(i)) | 0;
  }
  return hash & 0x7fffffff;
}

async function cancelAllAgentReminders(): Promise<void> {
  try {
    await reminderAgentManager.cancelAllReminders();
  } catch (error) {
    // 无有效代理提醒或包名尚未在代理提醒服务登记时按幂等成功处理。
    const code = (error as BusinessError)?.code;
    if (code !== 1700003 && code !== 1700004) {
      throw new Error('撤销代理提醒失败');
    }
  }
}

export class NotificationPresenter {
  private context: common.Context;
  private denied: boolean = false;

  constructor(context: common.Context) {
    this.context = context;
  }

  async getCapabilities(): Promise<Map<string, Object>> {
    const enabled = await notificationManager.isNotificationEnabled();
    const agent = supportsAgentReminder(this.context);
    const caps = new Map<string, Object>();
    caps.set('supported', true);
    caps.set('permissionStatus', enabled ? 'granted' : (this.denied ? 'denied' : 'notDetermined'));
    caps.set('canScheduleLocal', agent);
    caps.set('supportsAgentReminder', agent);
    caps.set('supportsBackgroundPoll', true);
    return caps;
  }

  async requestPermission(context: common.UIAbilityContext): Promise<boolean> {
    if (await notificationManager.isNotificationEnabled()) return true;
    try {
      await notificationManager.requestEnableNotification(context);
    } catch (error) {
      if ((error as BusinessError).code !== 1600004) throw new Error('申请通知权限失败');
    }
    this.denied = !(await notificationManager.isNotificationEnabled());
    return !this.denied;
  }

  async showImmediate(
    item: Map<string, Object>,
    publishWithLock?: (publish: () => Promise<void>) => Promise<void>,
  ): Promise<void> {
    const id = text(item, 'id');
    const slotType = slotTypeForChannel(item);
    const deepLink = text(item, 'deepLink');
    const agent = await wantAgent.getWantAgent({
      wants: [{
        bundleName: this.context.applicationInfo.name,
        abilityName: 'EntryAbility',
        uri: deepLink,
        parameters: { deepLink: deepLink },
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: requestCodeForId(id),
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
    });
    const request: notificationManager.NotificationRequest = {
      id: 0,
      label: id,
      notificationSlotType: slotType,
      wantAgent: agent,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: text(item, 'title'),
          text: text(item, 'body'),
        },
      },
    };
    const publish = async (): Promise<void> => {
      await notificationManager.publish(request);
    };
    if (publishWithLock) {
      await publishWithLock(publish);
    } else {
      await publish();
    }
  }

  private calendarRequest(
    item: Map<string, Object>,
    notificationId: number,
  ): reminderAgentManager.ReminderRequestCalendar {
    const date = new Date(fireAt(item));
    const deepLink = text(item, 'deepLink');
    const slotType = slotTypeForChannel(item);
    const request: reminderAgentManager.ReminderRequestCalendar = {
      reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR,
      dateTime: {
        year: date.getFullYear(), month: date.getMonth() + 1, day: date.getDate(),
        hour: date.getHours(), minute: date.getMinutes(), second: date.getSeconds(),
      },
      title: text(item, 'title'),
      content: text(item, 'body'),
      notificationId: notificationId,
      slotType: slotType,
      tapDismissed: true,
      wantAgent: {
        pkgName: this.context.applicationInfo.name,
        abilityName: 'EntryAbility',
        uri: deepLink,
        parameters: { deepLink: deepLink },
      },
    };
    return request;
  }

  async syncLocalReminders(payload: Map<string, Object>): Promise<number> {
    if (!(payload instanceof Map)) throw new Error('通知参数无效');
    const items = payload.get('items');
    if (!Array.isArray(items)) throw new Error('通知列表无效');
    const validItems = items as Array<Map<string, Object>>;
    for (const item of validItems) fireAt(item);
    // 无代理提醒 ACL 时直接跳过，不触发 notificationManager.cancelAll()，保留已有后台通知。
    if (!supportsAgentReminder(this.context)) return 0;
    const now = Date.now();
    const requests = validItems.filter((item: Map<string, Object>) => fireAt(item) > now)
      .sort((a: Map<string, Object>, b: Map<string, Object>) => fireAt(a) - fireAt(b))
      .slice(0, 30)
      .map((item: Map<string, Object>, index: number) => this.calendarRequest(item, index + 1));
    await cancelAllAgentReminders();
    let published = 0;
    for (const request of requests) {
      try {
        await reminderAgentManager.publishReminder(request);
        published += 1;
      } catch (_) {
        // 隔离单条发布错误，避免中断后续有效提醒。
      }
    }
    return published;
  }

  async cancelAll(): Promise<void> {
    try {
      if (supportsAgentReminder(this.context)) {
        await cancelAllAgentReminders();
      }
    } finally {
      await notificationManager.cancelAll();
    }
  }
}
