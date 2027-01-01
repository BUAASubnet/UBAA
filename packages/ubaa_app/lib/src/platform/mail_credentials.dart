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

  String get _key => LocalAccountStateStore.mailCredentialKey(accountId);

  SecureMaterialStore _materials() {
    final accounts = _accounts;
    if (accounts is LocalAccountStateStore) return accounts.materials;
    throw const SecureMaterialException();
  }

  Future<MailCredential?> read() => _access((_) async {
    final raw = await _materials().read(_key);
    if (raw == null) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const SecureMaterialException();
    }
    return MailCredential._decode(decoded);
  });

  Future<void> save(MailCredential credential) => _access((_) async {
    final normalizedEmail = credential.email.trim();
    final normalized = MailCredential(
      email: normalizedEmail,
      password: credential.password,
      aliases: _normalizeAliases(credential.aliases, normalizedEmail),
    ).._validate();
    await _materials().write(_key, jsonEncode(normalized._encode()));
  });

  /// 原子更新已保存邮箱凭据中的发件别名列表，保留原有主邮箱与专用密码。
  Future<void> updateAliases(List<String> aliases) => _access((_) async {
    final raw = await _materials().read(_key);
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
    await _materials().write(_key, jsonEncode(updated._encode()));
  });

  /// 读取已保存凭据中的发件别名（与密码解耦供同步层读取）。
  Future<List<String>> readAliases() async =>
      (await read())?.aliases ?? const [];

  /// 以加密恢复信封形式导出/导入（供 E2EE SecretsVault 使用，不含日志泄漏）。
  Future<String?> encodeForSync() async {
    final existing = await read();
    if (existing == null) return null;
    return jsonEncode({'email': existing.email, 'password': existing.password});
  }

  /// 从 E2EE 恢复的邮箱凭据写入本机安全存储，优先保留已有别名或传入的独立同步别名。
  Future<MailCredential> restoreFromSync(
    String payloadJson, {
    List<String>? aliases,
  }) => _access((_) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(payloadJson);
    } on FormatException {
      throw const SecureMaterialException();
    }
    if (decoded is! Map<String, Object?>) {
      throw const SecureMaterialException();
    }
    final email = decoded['email'];
    final password = decoded['password'];
    if (email is! String || password is! String) {
      throw const SecureMaterialException();
    }
    List<String> effectiveAliases = aliases ?? const [];
    if (aliases == null) {
      final raw = await _materials().read(_key);
      if (raw != null) {
        try {
          effectiveAliases = MailCredential._decode(jsonDecode(raw)).aliases;
        } on Object {
          effectiveAliases = const [];
        }
      }
    }
    final normalizedEmail = email.trim();
    final credential = MailCredential(
      email: normalizedEmail,
      password: password,
      aliases: _normalizeAliases(effectiveAliases, normalizedEmail),
    ).._validate();
    await _materials().write(_key, jsonEncode(credential._encode()));
    return credential;
  });

  Future<void> clear() => _access((_) async {
    await _materials().delete(_key);
  });
}
