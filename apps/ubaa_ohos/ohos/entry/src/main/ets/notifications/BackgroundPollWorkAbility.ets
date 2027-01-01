import { WorkSchedulerExtensionAbility, workScheduler } from '@kit.BackgroundTasksKit';
import { BackgroundPollScheduler } from './BackgroundPollScheduler';

export default class BackgroundPollWorkAbility extends WorkSchedulerExtensionAbility {
  private cancel?: () => void;

  onWorkStart(work: workScheduler.WorkInfo): void {
    this.cancel?.();
    let cancelled = false;
    this.cancel = (): void => { cancelled = true; };
    BackgroundPollScheduler.executeWorkPoll(this.context, () => cancelled)
      .catch(() => {
        // 扩展进程不记录授权或通知内容。未确认的投递保留到下次调度。
      })
      .finally(() => {
        if (!cancelled) {
          try {
            workScheduler.stopWork(work, false);
          } catch (_) {
            // 忽略系统已停止或移除任务时的错误。
          }
        }
      });
  }

  onWorkStop(_work: workScheduler.WorkInfo): void {
    this.cancel?.();
  }
}
