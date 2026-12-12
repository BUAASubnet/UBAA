import 'package:ubaa_bindings/ubaa_bindings.dart';

const supportedBridgeContractVersion = 112;

bool isCurrentBridgeContractVersion(int version) =>
    version == supportedBridgeContractVersion;

Future<void> disposeIncompatibleBridgeClient(BridgeClient client) async {
  try {
    await client.dispose();
  } on Object {
    // 合同已不兼容，释放失败也不能继续启动该 backend。
  }
}
