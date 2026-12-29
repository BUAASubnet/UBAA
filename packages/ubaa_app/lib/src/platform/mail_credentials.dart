import 'dart:convert';

import 'account_state.dart';
import 'material/secure_material_core.dart';

List<String> _normalizeAliases(List<String> raw, String primaryEmail) {
  final seen = <String>{primaryEmail.trim().toLowerCase()};
  final normalized = <String>[];
  for (final item in raw) {
    final trimmed = item.trim();
    if (trimmed.isEmpty) continue;
    if (seen.add(trimmed.toLowerCase())) {
      normalized.add(trimmed);
    }
  }
  return List<String>.unmodifiable(normalized);
}

/// 校园邮箱客户端专用密码凭据。禁止写入日志或诊断。
final class MailCredential {
  const MailCredential({
    required this.email,
    required this.password,
    this.aliases = const [],
  });

  final String email;
  final String password;
  final List<String> aliases;

  @override
  String toString() => 'MailCredential([REDACTED])';

  void _validate() {
    if (email.trim().isEmpty || password.trim().isEmpty) {
      throw const SecureMaterialException();
    }
  }

  Map<String, Object> _encode() {
    final normalizedEmail = email.trim();
    final normalizedAliases = _normalizeAliases(aliases, normalizedEmail);
    return {
      'email': normalizedEmail,
      'password': password,
      if (normalizedAliases.isNotEmpty) 'aliases': normalizedAliases,
    };
  }

  factory MailCredential._decode(Object? value) {
    if (value case {
      'email': final String email,
      'password': final String password,
    }) {
      final rawAliases = (value as Map<String, Object?>)['aliases'];
      final aliases = <String>[];
      if (rawAliases != null) {
        if (rawAliases is! List) {
          throw const SecureMaterialException();
        }
        for (final item in rawAliases) {
          if (item is! String) throw const SecureMaterialException();
          aliases.add(item);
        }
      }
      final normalizedEmail = email.trim();
      return MailCredential(
        email: normalizedEmail,
        password: password,
        aliases: _normalizeAliases(aliases, normalizedEmail),
      ).._validate();
    }
    throw const SecureMaterialException();
  }

  @override
  int get hashCode => Object.hash(email, password, Object.hashAll(aliases));

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! MailCredential ||
        email != other.email ||
        password != other.password ||
        aliases.length != other.aliases.length) {
      return false;
    }
    for (var i = 0; i < aliases.length; i++) {
      if (aliases[i] != other.aliases[i]) return false;
    }
    return true;
  }
}

/// 按本机账号隔离保存校园邮箱客户端专用密码（不复用单槽 `CredentialVault`）。
final class MailCredentialStore {
  MailCredentialStore(SecureMaterialStore materials, this.accountId)
    : _accounts = LocalAccountStateStore(materials);

  MailCredentialStore.fromSnapshot(
    this._accounts,
    LocalAccountSnapshot snapshot,
  ) : accountId = snapshot.state.account!.id,
      _owner = snapshot;

  MailCredentialStore.fromBinding(SharedAccountBinding binding)
    : this.fromSnapshot(binding.accounts, binding.snapshot);

  final AccountStateStore _accounts;
  final String accountId;
  LocalAccountSnapshot? _owner;

  @override
  String toString() => 'MailCredentialStore([REDACTED])';

  Future<T> _access<T>(Future<T> Function(LocalAccountSnapshot) action) {
    Future<T> run() async {
      final current = await _accounts.capture();
      if (current == null || current.state.account?.id != accountId) {
        throw const LocalAccountConflict();
      }
      final previous = _owner;
      if (previous != null &&
          previous.state.generation != current.state.generation) {
        throw const LocalAccountConflict();
      }
      _owner = current;
      return action(current);
    }

    final accounts = _accounts;
    return accounts is LocalAccountStateStore
        ? accounts.materials.coordinate(run)
        : run();
  }

  Future<MailCredential?> read() => _access((owner) async {
    final raw = await _accounts.readAccountMaterial(
      owner,
      AccountMaterial.mail,
    );
    if (raw == null) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const SecureMaterialException();
    }
    return MailCredential._decode(decoded);
  });

  Future<void> save(MailCredential credential) => _access((owner) async {
    final normalizedEmail = credential.email.trim();
    final normalized = MailCredential(
      email: normalizedEmail,
      password: credential.password,
      aliases: _normalizeAliases(credential.aliases, normalizedEmail),
    ).._validate();
    await _accounts.writeAccountMaterial(
      owner,
      AccountMaterial.mail,
      jsonEncode(normalized._encode()),
    );
  });

  /// 原子更新已保存邮箱凭据中的发件别名列表，保留原有主邮箱与专用密码。
  Future<void> updateAliases(List<String> aliases) => _access((owner) async {
    final raw = await _accounts.readAccountMaterial(
      owner,
      AccountMaterial.mail,
    );
    if (raw == null) throw const SecureMaterialException();
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const SecureMaterialException();
    }
    final existing = MailCredential._decode(decoded);
    final updated = MailCredential(
      email: existing.email,
      password: existing.password,
      aliases: _normalizeAliases(aliases, existing.email),
    ).._validate();
    await _accounts.writeAccountMaterial(
      owner,
      AccountMaterial.mail,
      jsonEncode(updated._encode()),
      previous: raw,
      compare: true,
    );
  });

  Future<void> clear() => _access((owner) async {
    await _accounts.writeAccountMaterial(owner, AccountMaterial.mail, null);
  });
}
