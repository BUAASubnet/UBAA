import 'dart:convert';
import '../credentials.dart';
import 'secure_material_core.dart';
import '../local_accounts.dart';

/// 保留旧 autoLogin 授权值；升级不会将关闭状态改为允许提交密码。
final class MaterialCredentialStore
    implements PlatformSecureCredentialStore, CoordinatedCredentialStore {
  MaterialCredentialStore(this.materials);
  final SecureMaterialStore materials;
  Future<void> _revoke(String namespace) async {
    if (namespace != 'com.buaa.ubaa.credentials.v1') return;
    final accounts = SecureLocalAccountStore(materials);
    if (await accounts.read() != null) await accounts.signOut();
  }

  /// 在同一材料事务内核对持久许可和密码所属账号。调用方提交前仍须再验代次。
  @override
  Future<Credential?> readForRestore(LocalAccountSnapshot snapshot) =>
      materials.coordinate(() async {
        if (!await SecureLocalAccountStore(
          materials,
        ).validate(snapshot, authoritative: true)) {
          return null;
        }
        final credential = await read('com.buaa.ubaa.credentials.v1');
        if (credential == null ||
            !credential.autoLogin ||
            credential.username.trim() != snapshot.state.account?.username) {
          return null;
        }
        return credential;
      });

  @override
  bool get isAvailable => materials.isAvailable;

  @override
  Future<Credential?> read(String namespace) => materials.coordinate(() async {
    try {
      final raw = await materials.read('credentials.$namespace');
      if (raw == null) return null;
      final value = jsonDecode(raw);
      if (value is! Map<String, dynamic> ||
          value['username'] is! String ||
          value['password'] is! String ||
          value['autoLogin'] is! bool) {
        throw const CredentialVaultException(
          CredentialVaultErrorCode.storageFailure,
        );
      }
      final credential = Credential(
        username: value['username'] as String,
        password: value['password'] as String,
        autoLogin: value['autoLogin'] as bool,
      );
      CredentialVault.validate(credential);
      return credential;
    } on Object {
      throw const CredentialVaultException(
        CredentialVaultErrorCode.storageFailure,
      );
    }
  });

  @override
  Future<void> write(String namespace, Credential credential) =>
      materials.coordinate(() async {
        CredentialVault.validate(credential);
        await _revoke(namespace);
        await writeForAccountTransition(namespace, credential);
      });

  @override
  Future<void> clear(String namespace) => materials.coordinate(() async {
    await _revoke(namespace);
    await clearForAccountTransition(namespace);
  });

  @override
  Future<void> writeForAccountTransition(
    String namespace,
    Credential credential,
  ) async {
    CredentialVault.validate(credential);
    _requireTransaction();
    try {
      await materials.write(
        'credentials.$namespace',
        jsonEncode({
          'username': credential.username,
          'password': credential.password,
          'autoLogin': credential.autoLogin,
        }),
      );
    } on Object {
      throw const CredentialVaultException(
        CredentialVaultErrorCode.storageFailure,
      );
    }
  }

  @override
  Future<void> clearForAccountTransition(String namespace) async {
    _requireTransaction();
    try {
      await materials.delete('credentials.$namespace');
    } on Object {
      throw const CredentialVaultException(
        CredentialVaultErrorCode.storageFailure,
      );
    }
  }

  void _requireTransaction() {
    if (!materials.coordinator.isCoordinating) {
      throw const CredentialVaultException(
        CredentialVaultErrorCode.storageFailure,
      );
    }
  }
}
