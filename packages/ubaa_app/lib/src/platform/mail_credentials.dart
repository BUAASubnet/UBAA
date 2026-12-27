import 'dart:convert';

import 'account_state.dart';
import 'material/secure_material_core.dart';

/// 校园邮箱客户端专用密码凭据。禁止写入日志或诊断。
final class MailCredential {
  const MailCredential({required this.email, required this.password});

  final String email;
  final String password;

  @override
  String toString() => 'MailCredential([REDACTED])';

  void _validate() {
    if (email.trim().isEmpty || password.trim().isEmpty) {
      throw const SecureMaterialException();
    }
  }

  Map<String, Object> _encode() => {
    'email': email.trim(),
    'password': password,
  };

  factory MailCredential._decode(Object? value) {
    if (value case {
      'email': final String email,
      'password': final String password,
    }) {
      return MailCredential(email: email.trim(), password: password)
        .._validate();
    }
    throw const SecureMaterialException();
  }

  @override
  int get hashCode => email.hashCode ^ password.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MailCredential &&
          email == other.email &&
          password == other.password;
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
    final normalized = MailCredential(
      email: credential.email.trim(),
      password: credential.password,
    ).._validate();
    await _materials().write(_key, jsonEncode(normalized._encode()));
  });

  Future<void> clear() => _access((_) async {
    await _materials().delete(_key);
  });
}
