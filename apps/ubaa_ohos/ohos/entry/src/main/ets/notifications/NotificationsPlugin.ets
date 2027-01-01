import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler,
  MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { common } from '@kit.AbilityKit';
import { BackgroundPollScheduler } from './BackgroundPollScheduler';
import { NotificationPresenter } from './NotificationPresenter';

export default class NotificationsPlugin implements FlutterPlugin, MethodCallHandler {
  private static pending: Promise<void> = Promise.resolve();
  private generation: number = 0;
  private attached: boolean = false;
  private context: common.UIAbilityContext;
  private presenter: NotificationPresenter;
  private channel: MethodChannel | null = null;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
    this.presenter = new NotificationPresenter(context);
  }

  getUniqueClassName(): string {
    return 'NotificationsPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.attached = true;
    this.generation++;
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'cn.edu.buaa.ubaa/notifications');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.attached = false;
    this.generation++;
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'getCapabilities' &&
      call.method !== 'requestPermission' &&
      call.method !== 'syncLocalReminders' &&
      call.method !== 'showImmediate' &&
      call.method !== 'syncBackgroundGrant' &&
      call.method !== 'revokeBackgroundGrant' &&
      call.method !== 'cancelAll') {
      result.notImplemented();
      return;
    }
    const generation = this.generation;
    const operation = NotificationsPlugin.pending.then(async (): Promise<void> => {
      if (!this.attached || this.generation !== generation) {
        throw new Error('notification engine detached');
      }
      await this.handle(call, result);
    });
    NotificationsPlugin.pending = operation.catch(() => {});
    operation.catch(() => {
      result.error('notification_failed', '系统通知操作失败', null);
    });
  }

  private async handle(call: MethodCall, result: MethodResult): Promise<void> {
    const args: Object | null | undefined = call.args as Object | null | undefined;
    switch (call.method) {
      case 'getCapabilities':
        result.success(await this.presenter.getCapabilities());
        return;
      case 'requestPermission':
        result.success(await this.presenter.requestPermission(this.context));
        return;
      case 'syncLocalReminders':
        if (!(args instanceof Map)) throw new Error('通知参数无效');
        await this.presenter.syncLocalReminders(args as Map<string, Object>);
        result.success(null);
        return;
      case 'showImmediate':
        if (!(args instanceof Map)) throw new Error('通知参数无效');
        await this.presenter.showImmediate(args as Map<string, Object>);
        result.success(null);
        return;
      case 'syncBackgroundGrant':
        if (!(args instanceof Map)) throw new Error('通知参数无效');
        result.success(await BackgroundPollScheduler.syncBackgroundGrant(this.context, args as Map<string, Object>));
        return;
      case 'revokeBackgroundGrant':
        if (!(args instanceof Map)) throw new Error('通知参数无效');
        await BackgroundPollScheduler.revokeBackgroundGrant(this.context, args as Map<string, Object>);
        result.success(null);
        return;
      case 'cancelAll':
        await this.presenter.cancelAll();
        result.success(null);
        return;
      default:
        result.notImplemented();
    }
  }
}
