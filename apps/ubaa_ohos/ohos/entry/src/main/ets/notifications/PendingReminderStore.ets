import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';

// 只保存系统返回的提醒编号。替换与撤销都在同一把文件锁内完成。
export class PendingReminderStore {
  private static pending: Promise<void> = Promise.resolve();
  private path: string;

  constructor(context: common.Context) {
    const appFilesDir = context.getApplicationContext?.()?.filesDir ?? context.filesDir;
    this.path = `${appFilesDir}/UBAA/pending-reminders.json`;
  }

  withLock(operation: () => Promise<void>): Promise<void> {
    const task = PendingReminderStore.pending.then(async (): Promise<void> => {
      const dir = this.path.substring(0, this.path.lastIndexOf('/'));
      if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
      const lock = fileIo.openSync(this.path + '.lock', fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
      try {
        await lock.lock(true);
        try {
          await operation();
        } finally {
          lock.unlock();
        }
      } finally {
        fileIo.closeSync(lock);
      }
    });
    PendingReminderStore.pending = task.then(() => {}, () => {});
    return task;
  }

  private unlinkIfExists(): void {
    try {
      if (fileIo.accessSync(this.path)) fileIo.unlinkSync(this.path);
    } catch (_) {
      // 忽略损坏文件清理失败，后续写入会覆盖。
    }
  }

  read(): number[] {
    if (!fileIo.accessSync(this.path)) return [];
    try {
      const parsed: Object = JSON.parse(fileIo.readTextSync(this.path));
      if (!Array.isArray(parsed) || !parsed.every((id: Object) => typeof id === 'number' && Number.isFinite(id))) {
        this.unlinkIfExists();
        return [];
      }
      return parsed as number[];
    } catch (_) {
      this.unlinkIfExists();
      return [];
    }
  }

  write(ids: number[]): void {
    if (ids.length === 0) {
      if (fileIo.accessSync(this.path)) fileIo.unlinkSync(this.path);
      return;
    }
    const tmp = this.path + '.tmp';
    const raw = JSON.stringify(ids);
    const file = fileIo.openSync(tmp, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      if (fileIo.writeSync(file.fd, raw) !== raw.length) throw new Error('提醒编号写入不完整');
      fileIo.fsyncSync(file.fd);
    } finally {
      fileIo.closeSync(file);
    }
    fileIo.renameSync(tmp, this.path);
  }
}
