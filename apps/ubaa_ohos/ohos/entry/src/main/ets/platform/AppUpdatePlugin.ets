import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler,
  MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { updateManager, productViewManager } from '@kit.StoreKit';
import { common, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

export default class AppUpdatePlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) { this.context = context; }

  getUniqueClassName(): string { return 'AppUpdatePlugin'; }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'cn.edu.buaa.ubaa/app-update');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    this.handle(call, result);
  }

  private async handle(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      switch (call.method) {
        case 'checkStoreUpdate':
        case 'showStoreUpdateDialog': {
          const update = await updateManager.checkAppUpdate(this.context);
          const available = update.updateAvailable === updateManager.UpdateAvailableCode.LATER_VERSION_EXIST;
          if (!available || call.method === 'checkStoreUpdate') {
            result.success(available);
            return;
          }
          const code = await updateManager.showUpdateDialog(this.context);
          result.success(code === updateManager.ShowUpdateResultCode.SHOW_DIALOG_SUCCESS);
          return;
        }
        case 'openStoreCard':
          result.success(await this.openStoreCard());
          return;
        default:
          result.notImplemented();
      }
    } catch (_) {
      result.success(false);
    }
  }

  private async openStoreCard(): Promise<boolean> {
    const bundleName = this.context.abilityInfo.bundleName;
    const wantParam: Want = { parameters: { bundleName: bundleName } };
    try {
      const appeared = await new Promise<boolean>((resolve): void => {
        let settled = false;
        let timer = -1;
        const finish = (value: boolean): void => {
          if (settled) {
            return;
          }
          settled = true;
          if (timer >= 0) {
            clearTimeout(timer);
            timer = -1;
          }
          resolve(value);
        };
        timer = setTimeout((): void => {
          finish(false);
        }, 8000);
        const callback: productViewManager.ProductViewCallback = {
          onAppear: (): void => {
            finish(true);
          },
          onError: (_error: BusinessError): void => {
            finish(false);
          },
          onDisappear: (): void => {
            finish(false);
          }
        };
        productViewManager.loadProduct(this.context, wantParam, callback);
      });
      if (appeared) return true;
    } catch (_) {
      // 部分系统不支持内嵌详情卡片，改由应用市场打开。
    }
    try {
      await this.context.startAbility({
        action: 'ohos.want.action.appdetail',
        uri: 'store://appgallery.huawei.com/app/detail?id=' + bundleName
      });
      return true;
    } catch (_) {
      return false;
    }
  }
}
