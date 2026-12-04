import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler,
  MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';

export default class QrScanPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  getUniqueClassName(): string {
    return 'QrScanPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'cn.edu.buaa.ubaa/qr-scan');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'scan') {
      result.notImplemented();
      return;
    }
    this.scan(result);
  }

  private async scan(result: MethodResult): Promise<void> {
    try {
      if (!canIUse('SystemCapability.Multimedia.Scan.ScanBarcode')) {
        result.error('unavailable', '系统扫码暂不可用', null);
        return;
      }
      const options: scanBarcode.ScanOptions = {
        scanTypes: [scanCore.ScanType.QR_CODE],
        enableMultiMode: false,
        enableAlbum: true,
      };
      // Scan Kit 的默认界面持有相机预授权，并通过系统相册选图。
      const scanned = await scanBarcode.startScanForResult(this.context, options);
      result.success(scanned.originalValue);
    } catch (error) {
      const failure = error as BusinessError;
      if (failure.code === scanCore.ScanErrorCode.SCAN_SERVICE_CANCELED) {
        result.success(null);
        return;
      }
      result.error('unavailable', '系统扫码暂不可用', null);
    }
  }
}
