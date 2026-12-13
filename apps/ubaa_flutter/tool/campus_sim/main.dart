import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:media_kit/media_kit.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart'
    show AppLink, bundledPrivacyPolicy;
import 'package:ubaa_flutter/media_kit_playback.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

import 'config.dart';
import 'materials.dart';
import 'media.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  var stage = '调试入口';
  final notice = Platform.isMacOS ? ValueNotifier<String?>(null) : null;
  void showWait() {
    if (notice?.value case final message?) {
      runApp(
        Directionality(
          textDirection: TextDirection.ltr,
          child: _message(message),
        ),
      );
    }
  }

  try {
    if (!kDebugMode || !const bool.fromEnvironment('UBAA_UX_SIM')) {
      throw StateError('模拟校园仅支持调试入口');
    }
    notice?.addListener(showWait);
    final host = await _open((value) => stage = value, notice);
    notice?.removeListener(showWait);
    runApp(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Banner(
          message: '模拟校园',
          location: BannerLocation.topStart,
          child: notice == null ? host : withKeychainNotice(notice, host),
        ),
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => stderr.writeln('UBAA_SIM:ready'),
    );
  } on Object catch (error) {
    notice?.removeListener(showWait);
    if (notice?.value == SimKeychain.failure) stage = SimKeychain.failure;
    if (error is StateError && error.message == SimKeychain.missing) {
      stage = SimKeychain.missing;
    }
    stderr.writeln('UBAA_SIM:failed:$stage:${error.runtimeType}');
    runApp(
      Directionality(
        textDirection: TextDirection.ltr,
        child: _message('模拟校园启动失败：$stage。请重新运行 just campus-sim。'),
      ),
    );
  }
}

Widget withKeychainNotice(ValueListenable<String?> notice, Widget host) =>
    ValueListenableBuilder<String?>(
      valueListenable: notice,
      child: host,
      builder: (_, message, child) => Stack(
        fit: StackFit.expand,
        children: [child!, if (message != null) _message(message)],
      ),
    );

Widget _message(String text) => ColoredBox(
  color: const Color(0xffffffff),
  child: Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        text,
        style: const TextStyle(color: Color(0xff222222), fontSize: 16),
      ),
    ),
  ),
);

Future<Widget> _open(
  ValueChanged<String> stage,
  ValueNotifier<String?>? notice,
) async {
  stage('读取应用标识');
  final env = Platform.isIOS
      ? (await const MethodChannel('cn.edu.ubaa.campussim/launch')
            .invokeMapMethod<String, String>('launch'))!
      : Platform.environment;
  final info = await PackageInfo.fromPlatform();
  stage('加载内置调试库');
  final executable = File(Platform.resolvedExecutable).parent;
  final bundle = Platform.isMacOS ? executable.parent : executable;
  const library = 'ubaa_flutter_bridge';
  await RustLib.init(
    externalLibrary: ExternalLibrary.open(
      '${bundle.path}/Frameworks/$library.framework/$library',
    ),
  );
  final hello = bridgeHello();
  try {
    verifyRuntime(
      bundleId: info.packageName,
      hello: hello,
      macos: Platform.isMacOS,
      simulator: Platform.isIOS && env.containsKey('UBAA_SIMULATOR_ID'),
    );
  } on StateError catch (error) {
    stage(error.message);
    rethrow;
  }
  stage('校园与模型中继');
  final campus = localOrigin(env['UBAA_SIM_CAMPUS']!);
  final bootstrap = await bootstrapSimulation(
    campus,
    env,
  ).timeout(const Duration(seconds: 10));
  HttpOverrides.global = bootstrap.media;
  stage('隔离目录');
  if (Platform.isIOS && env.containsKey('UBAA_CONFIG_DIR')) {
    throw StateError('iOS 模拟器只使用独立应用容器');
  }
  if (Platform.isMacOS &&
      env['UBAA_CONFIG_DIR']?.endsWith(
            '/.ubaa_local/campus-sim/macos/config',
          ) !=
          true) {
    throw StateError('模拟校园目录缺失');
  }
  await initializePrivateDirectory();
  final root = Directory(defaultConfigDirectory());
  stage('模拟安全存储');
  final reset = env['UBAA_SIM_RESET'] == '1';
  final keys = Platform.isMacOS
      ? await SimKeychain.prepareMac(
          root,
          campus,
          reset: reset,
          notice: notice!,
        )
      : await SimKeychain.prepareIos(reset: reset);
  if (reset) {
    stage('重置应用偏好');
    await SharedPreferencesAsync().clear();
  }
  stage('创建模拟目录');
  final dir = Platform.isMacOS
      ? root
      : await prepareCampus(root, campus, reset: reset);
  stage('安全存储读写探测');
  final materials = SecureMaterialStore(
    transport: SimMaterials(
      keys,
      bootstrap.profiles,
      initModels: env['UBAA_SIM_INIT_MODELS'] == '1',
    ),
    coordinator: MaterialCoordinator(directory: dir),
  );
  final accounts = SecureLocalAccountStore(materials);
  final recovery = await accounts.reconcileForStartup();
  await materials.probe();
  if (!materials.isAvailable) throw const SecureMaterialException();
  stage('本地应用服务');
  final version = '${info.version}+${info.buildNumber}';
  final service = await BridgeAppService.open(
    configDir: dir.path,
    serviceUrl: campus.toString(),
    channel: 'github',
    appVersion: version,
    platform: Platform.isIOS
        ? BridgeAppServicePlatform.ios
        : BridgeAppServicePlatform.macos,
    release: false,
    surface: BridgeAppServiceSurface.gui,
    policyVersion: bundledPrivacyPolicy.version,
    pendingHostPrivacy: true,
  );
  stage('播放器');
  MediaKit.ensureInitialized();
  return UbaaAppHost(
    backend: LiveBridgeAdapter(
      configDirOverride: dir.path,
      appServiceOverride: service,
    ),
    preferenceValues: PluginPreferenceValues(),
    localAccountStore: accounts,
    materialRecovery: recovery,
    credentialVault: PlatformCredentialVault(
      store: MaterialCredentialStore(materials),
    ),
    appInformation: _SimInformation(version),
    urlOpener: (_) async => false,
    media: campusSimMedia(
      videoPlayback: MediaKitVideoPlaybackCapability(
        localFile: (url) => bootstrap.media.video(url, dir),
      ),
    ),
  );
}

final class _SimInformation implements PlatformAppInformation {
  _SimInformation(this._version);
  final String _version;
  @override
  Future<String?> version() async => _version;
  @override
  Future<bool> open(AppLink link) async => false;
}
