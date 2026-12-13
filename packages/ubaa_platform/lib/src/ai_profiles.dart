import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:ubaa_domain/ai_endpoint.dart';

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
    this.campusAccess = false,
  });

  final String id;
  final String name;
  final String baseUrl;
  final String model;
  final String apiKey;
  final bool fullAccess;

  /// 独立于写入权限，仅当前账号、当前接收方可持续接收校园查询摘要。
  final bool campusAccess;

  @override
  String toString() => 'AiProfile([REDACTED])';

  void _validate() {
    if (id.isEmpty ||
        name.trim().isEmpty ||
        model.trim().isEmpty ||
        apiKey.trim().isEmpty ||
        !validAiEndpoint(baseUrl)) {
      throw const SecureMaterialException();
    }
  }

  Map<String, Object> _encode({required bool current}) => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'model': model,
    'apiKey': apiKey,
    if (fullAccess) 'autonomousWrites': true,
    if (current && campusAccess) 'campusAccess': true,
  };

  factory AiProfile._decode(Object? value) {
    if (value case {
      'id': String id,
      'name': String name,
      'baseUrl': String baseUrl,
      'model': String model,
      'apiKey': String apiKey,
    }) {
      return AiProfile(
        id: id,
        name: name,
        baseUrl: baseUrl,
        model: model,
        apiKey: apiKey,
        // 旧 fullAccess 未授权自主选目标或直接提交，不沿用。
        fullAccess: value['autonomousWrites'] == true,
        campusAccess: value['campusAccess'] == true,
      ).._validate();
    }
    throw const SecureMaterialException();
  }
}

/// 模型配置按本机账号独立保存，列表首项即当前服务。
final class AiProfileStore {
  AiProfileStore(SecureMaterialStore materials, this.accountId)
    : _accounts = SecureLocalAccountStore(materials);

  /// 以宿主启动或重认证时已确认的快照为准，不能在首次提问时另认同名登录。
  AiProfileStore.fromSnapshot(this._accounts, LocalAccountSnapshot snapshot)
    : accountId = snapshot.state.account!.id,
      _owner = snapshot;

  AiProfileStore.fromBinding(SharedAccountBinding binding)
    : this.fromSnapshot(binding.accounts, binding.snapshot);

  final SecureLocalAccountStore _accounts;
  final String accountId;
  LocalAccountSnapshot? _owner;
  SecureMaterialStore get _materials => _accounts.materials;
  String get _key => SecureLocalAccountStore.aiProfilesKey(accountId);

  @override
  String toString() => 'AiProfileStore([REDACTED])';

  /// 在同一材料锁内核对身份和读改写。恢复发布可续接，退出后重登须重新绑定。
  Future<T> _access<T>(Future<T> Function() action) =>
      _materials.coordinate(() async {
        final current = await _accounts.capture();
        if (current == null || current.state.account?.id != accountId) {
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

  /// 访问本机历史前核对账号与代次，不读取模型配置或密钥。
  Future<void> validateOwner() => _access(() async {});

  Future<SharedAccountBinding> syncBinding() => _access(_bindOwner);

  Future<String?> syncCode() => _access(
    () => _materials.read(SecureLocalAccountStore.aiSyncKey(accountId)),
  );

  /// 云端验证不持有材料锁。回写时重新核对账号和原密钥，避免覆盖另一设备恢复流程的结果。
  Future<void> saveVerifiedSyncCode(String? previous, String code) =>
      _access(() async {
        final slot = SecureLocalAccountStore.aiSyncKey(accountId);
        if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(code) ||
            await _materials.read(slot) != previous) {
          throw const SecureMaterialException();
        }
        if (previous != code) await _materials.write(slot, code);
      });

  /// 只有从未选择过的旧账号才按现有配置决定初始状态。开关不改写档案和许可。
  Future<bool> assistantEnabled() => _access(() async {
    final saved = await _materials.read(
      SecureLocalAccountStore.aiEnabledKey(accountId),
    );
    return saved == null ? (await _read()).isNotEmpty : saved == '1';
  });

  Future<void> setAssistantEnabled(bool enabled) => _access(
    () => _materials.write(
      SecureLocalAccountStore.aiEnabledKey(accountId),
      enabled ? '1' : '0',
    ),
  );

  Future<List<AiProfile>> load() => _access(_read);

  Future<SharedAccountBinding> _bindOwner() =>
      _accounts.bindSnapshot(_owner!, requireRestore: false);

  /// 只在打开个人记忆时读取已核实账号的缓存密钥。离开材料锁后再调用原生层。
  Future<T> withMemoryKey<T>(
    Future<T> Function(SharedAccountBinding, Uint8List) open,
  ) async {
    Uint8List? key;
    try {
      final binding = await _access(() async {
        final current = await _bindOwner();
        key = await _accounts.cacheKey(current.account);
        return current;
      });
      return await open(binding, key!);
    } finally {
      if (key case final bytes?) bytes.fillRange(0, bytes.length, 0);
    }
  }

  /// 在读取模型密钥的同一材料锁内签发本轮绑定，不因异步开连接而重新捕获账号。
  Future<({List<AiProfile> profiles, SharedAccountBinding binding})>
  loadBound() => _access(() async {
    final binding = await _bindOwner();
    return (profiles: await _read(), binding: binding);
  });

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

  // 清空也写入空列表，避免配置删除中断后触发整个账号的重置。
  Future<void> _write(List<AiProfile> profiles) => _materials.write(
    _key,
    jsonEncode([
      for (final (i, p) in profiles.indexed) p._encode(current: i == 0),
    ]),
  );

  /// 新建传空 ID 并设为当前服务。编辑保留原位置，更换地址时分配新 ID 并重置权限。
  Future<void> save(AiProfile profile) => _access(() async {
    final profiles = await _read();
    final index = profile.id.isEmpty ? null : _indexOf(profiles, profile.id);
    final old = index == null ? null : profiles[index];
    final changed = old != null && old.baseUrl != profile.baseUrl;
    final key = profile.apiKey.trim();
    if (changed && (key.isEmpty || key == old.apiKey.trim())) {
      throw const SecureMaterialException();
    }
    final saved = AiProfile(
      id: old == null || changed ? _newId() : old.id,
      name: profile.name,
      baseUrl: profile.baseUrl,
      model: profile.model,
      apiKey: key.isEmpty && old != null ? old.apiKey : key,
      fullAccess: !changed && profile.fullAccess,
      campusAccess:
          index == 0 &&
          !changed &&
          old?.model == profile.model &&
          profile.campusAccess,
    ).._validate();
    if (index == null) {
      profiles.insert(0, saved);
    } else {
      profiles[index] = saved;
    }
    await _write(profiles);
  });

  Future<void> select(String id) => _access(() async {
    final profiles = await _read();
    if (profiles.isNotEmpty && profiles.first.id == id) return;
    final selected = profiles.removeAt(_indexOf(profiles, id));
    await _write([selected, ...profiles]);
  });

  Future<void> delete(String id) => _access(() async {
    final profiles = await _read();
    profiles.removeAt(_indexOf(profiles, id));
    await _write(profiles);
  });

  Future<void> clear() => _access(() => _write(const []));

  static int _indexOf(List<AiProfile> profiles, String id) {
    final index = profiles.indexWhere((p) => p.id == id);
    if (index < 0) throw const SecureMaterialException();
    return index;
  }

  static String _newId() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}
