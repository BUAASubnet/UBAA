import 'dart:convert';
import 'dart:math';

import 'local_accounts.dart';
import 'material/secure_material_core.dart';

/// 包含模型密钥的本机配置。向界面传递展示字段时应排除密钥。
final class AiProfile {
  const AiProfile({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.model,
    required this.apiKey,
    this.fullAccess = false,
  });

  final String id;
  final String name;
  final String baseUrl;
  final String model;
  final String apiKey;
  final bool fullAccess;

  @override
  String toString() => 'AiProfile([REDACTED])';

  void _validate() {
    final url = Uri.tryParse(baseUrl);
    if (id.isEmpty ||
        name.trim().isEmpty ||
        model.trim().isEmpty ||
        apiKey.trim().isEmpty ||
        url == null ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment) {
      throw const SecureMaterialException();
    }
  }

  Map<String, Object> _encode() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'model': model,
    'apiKey': apiKey,
    'fullAccess': fullAccess,
  };

  factory AiProfile._decode(Object? value) {
    if (value case {
      'id': String id,
      'name': String name,
      'baseUrl': String baseUrl,
      'model': String model,
      'apiKey': String apiKey,
      'fullAccess': bool fullAccess,
    }) {
      return AiProfile(
        id: id,
        name: name,
        baseUrl: baseUrl,
        model: model,
        apiKey: apiKey,
        fullAccess: fullAccess,
      ).._validate();
    }
    throw const SecureMaterialException();
  }
}

/// 每个本机账号只用一条安全材料，列表首项即当前服务。
final class AiProfileStore {
  AiProfileStore(SecureMaterialStore materials, this._accountId)
    : _accounts = SecureLocalAccountStore(materials);

  final SecureLocalAccountStore _accounts;
  final String _accountId;
  LocalAccountSnapshot? _owner;
  SecureMaterialStore get _materials => _accounts.materials;
  String get _key => SecureLocalAccountStore.aiProfilesKey(_accountId);

  @override
  String toString() => 'AiProfileStore([REDACTED])';

  /// 在同一材料锁内核对身份和读改写。恢复发布可续接，退出后重登须重新绑定。
  Future<T> _access<T>(Future<T> Function() action) =>
      _materials.coordinate(() async {
        final current = await _accounts.capture();
        if (current == null || current.state.account?.id != _accountId) {
          throw const LocalAccountConflict();
        }
        final previous = _owner;
        if (previous != null &&
            previous.state.generation != current.state.generation) {
          await _accounts.recoverySuccessor(previous);
        }
        _owner = current;
        return action();
      });

  Future<List<AiProfile>> load() => _access(_read);

  Future<List<AiProfile>> _read() async {
    final raw = await _materials.read(_key);
    if (raw == null) return [];
    try {
      final items = jsonDecode(raw);
      if (items is! List) throw const SecureMaterialException();
      final profiles = items.map(AiProfile._decode).toList();
      if (profiles.map((p) => p.id).toSet().length != profiles.length) {
        throw const SecureMaterialException();
      }
      return profiles;
    } on FormatException {
      throw const SecureMaterialException();
    }
  }

  Future<void> _write(List<AiProfile> profiles) => profiles.isEmpty
      ? _materials.delete(_key)
      : _materials.write(
          _key,
          jsonEncode([for (final p in profiles) p._encode()]),
        );

  /// 新建传空 ID。仅地址未变时允许留空密钥沿用原值。
  Future<void> save(AiProfile profile) => _access(() async {
    final profiles = await _read();
    final old = profile.id.isEmpty ? null : _take(profiles, profile.id);
    final changed = old != null && old.baseUrl != profile.baseUrl;
    final key = profile.apiKey.trim();
    if (changed && (key.isEmpty || key == old.apiKey.trim())) {
      throw const SecureMaterialException();
    }
    final saved = AiProfile(
      id: old?.id ?? _newId(),
      name: profile.name,
      baseUrl: profile.baseUrl,
      model: profile.model,
      apiKey: key.isEmpty && old != null ? old.apiKey : key,
      fullAccess: !changed && profile.fullAccess,
    ).._validate();
    await _write([saved, ...profiles]);
  });

  Future<void> select(String id) => _access(() async {
    final profiles = await _read();
    if (profiles.isNotEmpty && profiles.first.id == id) return;
    final selected = _take(profiles, id);
    await _write([selected, ...profiles]);
  });

  Future<void> delete(String id) => _access(() async {
    final profiles = await _read();
    _take(profiles, id);
    await _write(profiles);
  });

  Future<void> clear() => _access(() => _materials.delete(_key));

  static AiProfile _take(List<AiProfile> profiles, String id) {
    final index = profiles.indexWhere((p) => p.id == id);
    if (index < 0) throw const SecureMaterialException();
    return profiles.removeAt(index);
  }

  static String _newId() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}
