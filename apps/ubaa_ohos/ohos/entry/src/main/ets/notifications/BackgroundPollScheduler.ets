import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { workScheduler } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { notificationManager } from '@kit.NotificationKit';
import bgNapi from 'libubaa_bg_napi.so';
import {
  NotificationGrantStore, validateAccountId, withNotificationLock, writeFileBytes,
} from './NotificationGrantStore';
import { NotificationPresenter } from './NotificationPresenter';

const WORK_ID = 1;
// 9700004: workScheduler Check on workInfo failed（包含任务不存在等情况），停止任务时按幂等处理。
const WORK_INFO_CHECK_FAILED_CODE = 9700004;
const grants = new NotificationGrantStore();

interface ActivePoll {
  accountId: string;
  configDir: string;
  intervalMinutes: number;
}

interface PollResult {
  deliveries: Array<Record<string, Object>>;
}

function pointerPath(context: common.Context): string {
  const dir = context.getApplicationContext().filesDir;
  return `${dir}/UBAA/background-poll-active.json`;
}

function grantPath(active: ActivePoll): string {
  validateAccountId(active.accountId);
  if (!active.configDir.startsWith('/')) throw new Error('配置目录无效');
  return `${active.configDir}/accounts/${active.accountId}/notification-grant.enc`;
}

function target(args: Map<string, Object>): ActivePoll {
  const id = args.get('accountId');
  const dir = args.get('configDir');
  const interval = args.get('intervalMinutes') ?? 30;
  if (typeof id !== 'string' || typeof dir !== 'string' ||
    typeof interval !== 'number' || !Number.isSafeInteger(interval)) {
    throw new Error('后台通知参数无效');
  }
  const active: ActivePoll = { accountId: id, configDir: dir, intervalMinutes: interval };
  if (id.length > 0) grantPath(active);
  return active;
}

function unlinkQuietly(path: string): void {
  try {
    if (fileIo.accessSync(path)) fileIo.unlinkSync(path);
  } catch (_) {
    // 忽略损坏指针清理失败，后续写入会覆盖。
  }
}

function readPointer(path: string): ActivePoll | null {
  if (!fileIo.accessSync(path)) return null;
  try {
    const raw: Object = JSON.parse(fileIo.readTextSync(path)) as Object;
    if (typeof raw !== 'object' || raw === null) {
      unlinkQuietly(path);
      return null;
    }
    const active = raw as ActivePoll;
    if (typeof active.accountId !== 'string' || active.accountId.length === 0 ||
      typeof active.configDir !== 'string' || active.configDir.length === 0 ||
      typeof active.intervalMinutes !== 'number' || !Number.isSafeInteger(active.intervalMinutes) ||
      active.intervalMinutes <= 0) {
      unlinkQuietly(path);
      return null;
    }
    grantPath(active);
    return active;
  } catch (_) {
    unlinkQuietly(path);
    return null;
  }
}

function buildWorkInfo(
  context: common.Context,
  workId: number,
  repeatCycleTime: number,
  networkType: workScheduler.NetworkType = workScheduler.NetworkType.NETWORK_TYPE_ANY,
  isRepeat: boolean = true,
  isPersisted: boolean = true,
): workScheduler.WorkInfo {
  return {
    workId: workId,
    bundleName: context.applicationInfo.name,
    abilityName: 'BackgroundPollWorkAbility',
    networkType: networkType,
    isRepeat: isRepeat,
    repeatCycleTime: repeatCycleTime,
    isPersisted: isPersisted,
  };
}

function workInfo(context: common.Context, minutes: number): workScheduler.WorkInfo {
  return buildWorkInfo(context, WORK_ID, Math.max(minutes, 120) * 60 * 1000);
}

async function revokeArtifacts(active: ActivePoll): Promise<void> {
  try {
    await grants.delete(active.accountId, grantPath(active));
  } finally {
    if (!(await bgNapi.revokeAccount(active.configDir, active.accountId))) {
      throw new Error('撤销后台通知存储失败');
    }
  }
}

function stopWorkQuietly(work: workScheduler.WorkInfo, ignoreAll: boolean = false): void {
  try {
    workScheduler.stopWork(work, true);
  } catch (error) {
    const err = error as BusinessError;
    if (!ignoreAll && err?.code !== WORK_INFO_CHECK_FAILED_CODE) {
      throw new Error('停止后台任务失败');
    }
  }
}

// 调用方持有活跃指针锁。即使系统调度服务失败，也必须撤销密钥和通知库。
async function deactivate(
  context: common.Context,
  path: string,
  active: ActivePoll | null,
  ignoreStopErrors: boolean = false,
): Promise<void> {
  try {
    if (fileIo.accessSync(path)) fileIo.unlinkSync(path);
  } finally {
    try {
      stopWorkQuietly(workInfo(context, active?.intervalMinutes ?? 30), ignoreStopErrors);
    } finally {
      if (active) await revokeArtifacts(active);
    }
  }
}

export class BackgroundPollScheduler {
  static withPollLock<T>(context: common.Context, operation: () => Promise<T>): Promise<T> {
    return withNotificationLock<T>(pointerPath(context) + '.lock', operation);
  }

  static stopWorkAfterPoll(context: common.Context, work: workScheduler.WorkInfo): void {
    const cleanWork = buildWorkInfo(
      context,
      work.workId,
      work.repeatCycleTime ?? 120 * 60 * 1000,
      work.networkType ?? workScheduler.NetworkType.NETWORK_TYPE_ANY,
      work.isRepeat ?? true,
      work.isPersisted ?? true,
    );
    try {
      workScheduler.stopWork(cleanWork, false);
    } catch (_) {
      // 忽略系统已停止或移除任务时的错误。
    }
  }

  static async syncBackgroundGrant(context: common.Context, args: Map<string, Object>): Promise<boolean> {
    const json = args.get('grantJson');
    if (args.get('enabled') !== true || typeof json !== 'string' || json.length === 0) {
      await BackgroundPollScheduler.revokeBackgroundGrant(context, args);
      return true;
    }
    const next = target(args);
    const file = grantPath(next);
    const path = pointerPath(context);
    return withNotificationLock<boolean>(path + '.lock', async (): Promise<boolean> => {
      const old = readPointer(path);
      const same = old?.accountId === next.accountId && old.configDir === next.configDir;
      if (old && !same) await deactivate(context, path, old, true);
      const plaintext = new util.TextEncoder().encodeInto(json);
      try {
        await grants.write(next.accountId, file, plaintext);
        const bytes = new util.TextEncoder().encodeInto(JSON.stringify(next));
        await writeFileBytes(path, bytes);
      } catch (_) {
        // 首次启用失败时不能留下通配撤销找不到的密钥和授权文件。
        if (!same) await grants.delete(next.accountId, file);
        throw new Error('保存后台通知授权失败');
      } finally {
        plaintext.fill(0);
      }
      try {
        const work = workInfo(context, next.intervalMinutes);
        if (old && same) {
          stopWorkQuietly(workInfo(context, old.intervalMinutes), true);
        }
        workScheduler.startWork(work);
        return true;
      } catch (_) {
        return false;
      }
    });
  }

  static async revokeBackgroundGrant(context: common.Context, args: Map<string, Object>): Promise<void> {
    const requested = target(args);
    const path = pointerPath(context);
    await withNotificationLock<void>(path + '.lock', async (): Promise<void> => {
      const active = readPointer(path);
      if (!requested.accountId || active?.accountId === requested.accountId) {
        await deactivate(context, path, active, active === null);
        return;
      }
      try {
        if (!active || args.get('clearForeignActive') === true) {
          await deactivate(context, path, active, active === null);
        }
      } finally {
        await revokeArtifacts(requested);
      }
    });
  }

  static async executeWorkPoll(context: common.Context, isCancelled: () => boolean): Promise<void> {
    if (isCancelled() || !(await notificationManager.isNotificationEnabled())) return;
    const path = pointerPath(context);
    const active = await withNotificationLock<ActivePoll | null>(path + '.lock',
      async (): Promise<ActivePoll | null> => readPointer(path));
    if (!active || isCancelled()) return;
    const file = grantPath(active);
    const snapshot = await grants.readWithSha256(active.accountId, file);
    if (!snapshot) return;
    const bytes = snapshot.plaintext;
    const sha = snapshot.sealedSha256Hex;
    try {
      if (isCancelled()) return;
      const raw = await bgNapi.runPoll(active.configDir, bytes, sha, Date.now(), 90000);
      const result = JSON.parse(raw) as PollResult;
      if (isCancelled() || !result.deliveries.length || !(await notificationManager.isNotificationEnabled())) return;

      // Rust 已提交待投递事件。仅将最终授权复查与短暂系统通知提交串行在锁内，网络请求与 WantAgent 构造继续在锁外。
      let authorized = true;
      const checkAuthorizedLocked = async (): Promise<boolean> => {
        if (isCancelled()) return false;
        const current = readPointer(path);
        return current?.accountId === active.accountId && current.configDir === active.configDir &&
          (await grants.readSealedSha256Hex(file)) === sha && !isCancelled();
      };
      const presenter = new NotificationPresenter(context);
      const presented: string[] = [];
      for (const delivery of result.deliveries) {
        const id = delivery['id'];
        if (typeof id !== 'string' || id.length === 0) continue;
        if (isCancelled() || !authorized) break;
        const item = new Map<string, Object>();
        for (const key of Object.keys(delivery)) item.set(key, delivery[key]);
        try {
          await presenter.showImmediate(item, async (publish: () => Promise<void>): Promise<void> => {
            await withNotificationLock<void>(path + '.lock', async (): Promise<void> => {
              let allowed = false;
              try {
                allowed = await checkAuthorizedLocked();
              } catch (_) {
                allowed = false;
              }
              if (!allowed) {
                authorized = false;
                throw new Error('后台通知已取消');
              }
              await publish();
            });
          });
          presented.push(id);
        } catch (_) {
          if (!authorized) break;
          // 发布失败的事件留待下次投递。
        }
      }
      if (presented.length > 0 && !isCancelled()) {
        await bgNapi.ackDeliveries(active.configDir, bytes, sha, JSON.stringify(presented));
      }
    } finally {
      bytes.fill(0);
    }
  }
}
