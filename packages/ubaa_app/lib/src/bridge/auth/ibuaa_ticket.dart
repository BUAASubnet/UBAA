import 'dart:developer' as developer;
import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../contract_version.dart';

Future<void> bridgeBindIbuaaTicketKey(
  BridgeClient client,
  SharedAccountBinding binding, {
  required void Function() checkOpen,
}) async {
  if (!isCurrentBridgeContractVersion(client.contractVersion())) return;
  await binding.validate();
  checkOpen();
  Uint8List? key;
  try {
    try {
      key = await binding.accounts.cacheKey(binding.account);
    } on Object {
      developer.log('安全存储无法提供原生会话缓存密钥', name: 'ubaa.secure_material');
    }
    // 读取安全材料可能跨越换号。Core 会再次核对同一共享版本再写盘。
    await binding.validate();
    checkOpen();
    await client.bindIbuaaTicketKey(
      accountId: key == null ? null : binding.account.username,
      key: key,
    );
  } finally {
    if (key != null) key.fillRange(0, key.length, 0);
  }
}

Future<void> bridgeReleaseRevokedAccount(
  BridgeClient client,
  SharedAccountBinding revoked,
) async {
  if (!revoked.isRevocation) throw const LocalAccountConflict();
  await revoked.validate();
  final native = await BridgeSharedAccount.capture(
    directory: revoked.directory,
    generation: BigInt.from(revoked.generation),
    retainSession: false,
  );
  try {
    await client.releaseRevokedSharedAccountForLogin(scope: native);
  } finally {
    native.dispose();
  }
}
