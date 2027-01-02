import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { AbilityConstant, Want } from '@kit.AbilityKit';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import AppUpdatePlugin from '../platform/AppUpdatePlugin';
import AgendaFilePlugin from '../platform/AgendaFilePlugin';
import GalleryImagePlugin from '../platform/GalleryImagePlugin';
import QrScanPlugin from '../platform/QrScanPlugin';
import SystemCalendarPlugin from '../platform/SystemCalendarPlugin';
import NotificationsPlugin from '../notifications/NotificationsPlugin';
import HomeCardPlugin from '../homecard/HomeCardPlugin';
import { captureLaunch } from '../homecard/HomeCardLaunch';

export default class EntryAbility extends FlutterAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    captureLaunch(want);
    super.onCreate(want, launchParam);
  }

  onNewWant(want: Want, launchParams: AbilityConstant.LaunchParam): void {
    captureLaunch(want);
    super.onNewWant(want, launchParams);
  }

  configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine);
    GeneratedPluginRegistrant.registerWith(flutterEngine);
    flutterEngine.getPlugins()?.add(new AppUpdatePlugin(this.context));
    flutterEngine.getPlugins()?.add(new AgendaFilePlugin(this.context));
    flutterEngine.getPlugins()?.add(new GalleryImagePlugin(this.context));
    flutterEngine.getPlugins()?.add(new QrScanPlugin(this.context));
    flutterEngine.getPlugins()?.add(new SystemCalendarPlugin(this.context));
    flutterEngine.getPlugins()?.add(new NotificationsPlugin(this.context));
    flutterEngine.getPlugins()?.add(new HomeCardPlugin(this.context));
  }
}
