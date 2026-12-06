import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

PlatformCapabilities fixtureCapabilities() => PlatformCapabilities(
  credentialVault: MemoryCredentialVault(),
  photoPicker: MemoryPhotoPicker(),
  qrScanner: MemoryQrScanner(),
  permissionGateway: MemoryPermissionGateway(),
  locationProvider: MemoryLocationProvider(),
);

const fixtureSafeHostPhoto = YgdkPhotoInput(
  bytes: [1, 2, 3],
  fileName: 'safe.jpg',
  mimeType: 'image/jpeg',
);

/// 只读脱敏 Bridge 替身：保留登录与读取，写入抛出 [BackendException(permissionDenied)]。
FakeBridgeAdapter fixtureHostReadOnlyBackend({
  FakeBridgeSessionClient? client,
}) {
  final target =
      client ??
      (FakeBridgeSessionClient()
        ..savedSession = true
        ..onWrite = (_) async =>
            throw const BackendException(UbaaErrorCode.permissionDenied));
  return FakeBridgeAdapter(
    openClientFactory: () => target,
    accountClientFactory: (_, _) => target,
  );
}
