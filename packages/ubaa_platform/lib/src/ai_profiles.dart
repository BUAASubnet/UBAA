import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:ubaa_domain/ai_endpoint.dart';
import 'package:ubaa_domain/ubaa_domain.dart'
    show AiDataCategory, AiProfilePermissions, AiProbeRecord;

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
    AiDialect? dialect,
    this.permissions,
    this.probe,
  }) : dialectSetting = dialect;

  final String id;
  final String name;
  final String baseUrl;
  final String model;
  final String apiKey;
  final bool fullAccess;

  /// 独立于写入权限，仅当前账号、当前接收方可持续接收校园查询摘要。
  final bool campusAccess;
  final AiDialect? dialectSetting;
  AiDialect get dialect => dialectSetting ?? AiDialect.auto;
  final AiProfilePermissions? permissions;
  final AiProbeRecord? probe;

  /// 保存与试连采用同一规则。只有原接收方可沿用原密钥，本机可不提供密钥。
  static String resolveKey(AiProfile? saved, String address, String? input) {
    final supplied = input?.trim() ?? '';
    final same = saved != null && sameAiEndpoint(saved.baseUrl, address);
    final key = supplied.isEmpty && same ? saved.apiKey.trim() : supplied;
    if (!validAiEndpoint(address) ||
        (key.isEmpty && aiEndpointRequiresKey(address)) ||
        (!same && key.isNotEmpty && saved?.apiKey.trim() == key)) {
      throw const SecureMaterialException();
    }
    return key;
  }

  @override
  String toString() => 'AiProfile([REDACTED])';

  void _validate() {
    if (id.isEmpty ||
        name.trim().isEmpty ||
        model.trim().isEmpty ||
        (apiKey.trim().isEmpty && aiEndpointRequiresKey(baseUrl)) ||
        !validAiEndpoint(baseUrl)) {
      throw const SecureMaterialException();
    }
  }

  Map<String, Object> _encode({
    required bool current,
    AiProbeRecord? tested,
  }) => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'model': model,
    'apiKey': apiKey,
    'dialect': dialect.name,
    if (permissions case final choice?) ...{
      'dataAccess': [for (final category in choice.categories) category.name],
      if (choice.automatic) 'continuousWrites': true,
    },
    if ((tested ?? probe) case final result?)
      'probe': {
        'streaming': result.streaming,
        'tools': result.tools,
        'nonStreaming': result.nonStreaming,
        'structuredOutput': ?result.structuredOutput,
      },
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
      final rawDialect = value['dialect'];
      final dialect = rawDialect == null
          ? AiDialect.auto
          : AiDialect.values
                .where((item) => item.name == rawDialect)
                .firstOrNull;
      if (dialect == null) throw const SecureMaterialException();
      return AiProfile(
        dialect: dialect,
        permissions: _permissions(value),
        probe: _probe(value['probe']),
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

  static AiProfilePermissions? _permissions(Map<dynamic, dynamic> row) {
    final names = row['dataAccess'];
    if (names is! List || names.any((name) => name is! String)) return null;
    return AiProfilePermissions(
      categories: AiDataCategory.values.where(
        (item) => names.contains(item.name),
      ),
      automatic: row['continuousWrites'] == true,
    );
  }

  static AiProbeRecord? _probe(Object? data) {
    if (data case {
      'streaming': bool streaming,
      'tools': bool tools,
      'nonStreaming': bool fallback,
    }) {
      return (
        streaming: streaming,
        tools: tools,
        nonStreaming: fallback,
        structuredOutput: data['structuredOutput'] is bool
            ? data['structuredOutput'] as bool
            : null,
      );
    }
    return null;
  }
}

typedef _Rows = ({List<AiProfile> profiles, List<Object?> damaged});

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

  Future<List<AiProfile>> _read() async => (await _rows()).profiles;

  /// 错行不参与选择、授权或取钥；写入其他配置时保留原件，只有明确清除才删除。
  Future<_Rows> _rows() async {
    final raw = await _materials.read(_key);
    final rows = (profiles: <AiProfile>[], damaged: <Object?>[]);
    if (raw == null) return rows;
    final Object? items;
    try {
      items = jsonDecode(raw);
    } on FormatException {
      throw const SecureMaterialException();
    }
    if (items is! List) throw const SecureMaterialException();
    final seen = <String>{};
    final duplicates = <String>{};
    for (final item in items) {
      if (item case {'id': String id} when !seen.add(id)) duplicates.add(id);
    }
    for (final item in items) {
      try {
        final profile = AiProfile._decode(item);
        if (duplicates.contains(profile.id)) {
          throw const SecureMaterialException();
        }
        rows.profiles.add(profile);
      } on SecureMaterialException {
        rows.damaged.add(item);
      }
    }
    if (items.isNotEmpty && rows.profiles.isEmpty) {
      throw const SecureMaterialException();
    }
    return rows;
  }

  Future<void> _write(_Rows rows, {String? testedId, AiProbeRecord? probe}) =>
      _materials.write(
        _key,
        jsonEncode([
          for (final (i, p) in rows.profiles.indexed)
            p._encode(current: i == 0, tested: testedId == p.id ? probe : null),
          ...rows.damaged,
        ]),
      );

  /// 只更新发起探测时的连接，不用旧快照回写权限、名称和当前选择。
  Future<void> recordProbe(AiProfile tested, AiProbeRecord probe) => _access(
    () async {
      final rows = await _rows();
      final current = rows.profiles.where((p) => p.id == tested.id).firstOrNull;
      if (current == null ||
          !sameAiEndpoint(current.baseUrl, tested.baseUrl) ||
          current.apiKey != tested.apiKey ||
          current.model != tested.model ||
          current.dialect != tested.dialect ||
          current.probe == probe) {
        return;
      }
      await _write(rows, testedId: tested.id, probe: probe);
    },
  );

  /// 旧表单不提供分类授权或方言时保留原选择。换接收方只保存新连接。
  Future<void> save(AiProfile profile) => _access(() async {
    final rows = await _rows();
    final profiles = rows.profiles;
    final index = profile.id.isEmpty ? null : _indexOf(profiles, profile.id);
    final old = index == null ? null : profiles[index];
    final address = profile.baseUrl.trim();
    final changed = old != null && !sameAiEndpoint(old.baseUrl, address);
    final key = AiProfile.resolveKey(old, address, profile.apiKey);
    final dialect = profile.dialectSetting ?? (changed ? null : old?.dialect);
    final resetProbe =
        old != null &&
        (changed ||
            old.model != profile.model ||
            old.apiKey != key ||
            old.dialect != dialect);
    final saved = AiProfile(
      id: old == null || changed ? _newId() : old.id,
      name: profile.name,
      baseUrl: address,
      model: profile.model,
      apiKey: key,
      dialect: dialect,
      permissions: changed ? null : profile.permissions ?? old?.permissions,
      probe: resetProbe ? null : profile.probe ?? old?.probe,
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
    await _write(rows);
  });

  Future<void> select(String id) => _access(() async {
    final rows = await _rows();
    final profiles = rows.profiles;
    if (profiles.isNotEmpty && profiles.first.id == id) return;
    profiles.insert(0, profiles.removeAt(_indexOf(profiles, id)));
    await _write(rows);
  });

  Future<void> delete(String id) => _access(() async {
    final rows = await _rows();
    rows.profiles.removeAt(_indexOf(rows.profiles, id));
    await _write(rows);
  });

  // 写入空列表，避免配置删除中断后触发整个账号的重置。
  Future<void> clear() => _access(() => _materials.write(_key, '[]'));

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
