import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:ubaa_domain/ai_endpoint.dart';
import 'package:ubaa_domain/ubaa_domain.dart' show AiProbeRecord;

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
    this.consentConfirmed = true,
    AiDialect? dialect,
    this.probe,
  }) : dialectSetting = dialect;

  final String id;
  final String name;
  final String baseUrl;
  final String model;
  final String apiKey;
  final bool consentConfirmed;
  final AiDialect? dialectSetting;
  AiDialect get dialect => dialectSetting ?? AiDialect.auto;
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

  Map<String, Object> _encode({AiProbeRecord? tested}) => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'model': model,
    'apiKey': apiKey,
    'dialect': dialect.name,
    if (consentConfirmed) 'unifiedConsent': true,
    if ((tested ?? probe) case final result?)
      'probe': {
        'streaming': result.streaming,
        'tools': result.tools,
        'nonStreaming': result.nonStreaming,
        'structuredOutput': ?result.structuredOutput,
      },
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
        consentConfirmed: value['unifiedConsent'] == true,
        probe: _probe(value['probe']),
        id: id,
        name: name,
        baseUrl: baseUrl,
        model: model,
        apiKey: apiKey,
      ).._validate();
    }
    throw const SecureMaterialException();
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

typedef _Rows = ({
  LocalAccountSnapshot owner,
  String? original,
  List<AiProfile> profiles,
  List<Object?> damaged,
});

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

  final AccountStateStore _accounts;
  final String accountId;
  LocalAccountSnapshot? _owner;
  @override
  String toString() => 'AiProfileStore([REDACTED])';

  Future<T> _access<T>(Future<T> Function(LocalAccountSnapshot) action) {
    Future<T> run() async {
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
      return action(current);
    }

    final accounts = _accounts;
    return accounts is SecureLocalAccountStore
        ? accounts.materials.coordinate(run)
        : run();
  }

  String _key(AssistantMaterial slot) => switch (slot) {
    AssistantMaterial.profiles => SecureLocalAccountStore.aiProfilesKey(
      accountId,
    ),
    AssistantMaterial.enabled => SecureLocalAccountStore.aiEnabledKey(
      accountId,
    ),
    AssistantMaterial.syncCode => SecureLocalAccountStore.aiSyncKey(accountId),
  };

  Future<String?> _get(LocalAccountSnapshot owner, AssistantMaterial slot) {
    final accounts = _accounts;
    if (accounts is DesktopAccountStore) {
      return accounts.readAssistant(owner, slot);
    }
    return (accounts as SecureLocalAccountStore).materials.read(_key(slot));
  }

  Future<void> _put(
    LocalAccountSnapshot owner,
    AssistantMaterial slot,
    String? previous,
    String value,
  ) {
    final accounts = _accounts;
    if (accounts is DesktopAccountStore) {
      return accounts.writeAssistant(owner, slot, previous, value);
    }
    return (accounts as SecureLocalAccountStore).materials.write(
      _key(slot),
      value,
    );
  }

  Future<void> validateOwner() => _access((_) async {});

  Future<SharedAccountBinding> syncBinding() => _access(_bindOwner);

  Future<String?> syncCode() =>
      _access((owner) => _get(owner, AssistantMaterial.syncCode));

  Future<void> saveVerifiedSyncCode(String? previous, String code) =>
      _access((owner) async {
        const slot = AssistantMaterial.syncCode;
        if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(code) ||
            (_accounts is SecureLocalAccountStore &&
                await _get(owner, slot) != previous)) {
          throw const SecureMaterialException();
        }
        if (previous != code || _accounts is DesktopAccountStore) {
          await _put(owner, slot, previous, code);
        }
      });

  Future<bool> assistantEnabled() => _access((owner) async {
    final saved = await _get(owner, AssistantMaterial.enabled);
    return saved == null ? (await _read(owner)).isNotEmpty : saved == '1';
  });

  Future<void> setAssistantEnabled(bool enabled) => _access((owner) async {
    const slot = AssistantMaterial.enabled;
    final previous = _accounts is DesktopAccountStore
        ? await _get(owner, slot)
        : null;
    await _put(owner, slot, previous, enabled ? '1' : '0');
  });

  Future<List<AiProfile>> load() => _access(_read);

  Future<SharedAccountBinding> _bindOwner(LocalAccountSnapshot owner) =>
      _accounts.bindSnapshot(owner, requireRestore: false);

  /// 只在打开个人记忆时读取已核实账号的缓存密钥。离开材料锁后再调用原生层。
  Future<T> withMemoryKey<T>(
    Future<T> Function(SharedAccountBinding, Uint8List) open,
  ) async {
    Uint8List? key;
    try {
      final binding = await _access((owner) async {
        final current = await _bindOwner(owner);
        final accounts = _accounts;
        key = accounts is DesktopAccountStore
            ? await accounts.boundCacheKey(owner)
            : await accounts.cacheKey(current.account);
        return current;
      });
      return await open(binding, key!);
    } finally {
      if (key case final bytes?) bytes.fillRange(0, bytes.length, 0);
    }
  }

  /// 用同一账号代次签发绑定并读取模型密钥，异步开连接时不重新捕获账号。
  Future<({List<AiProfile> profiles, SharedAccountBinding binding})>
  loadBound() => _access((owner) async {
    final binding = await _bindOwner(owner);
    return (profiles: await _read(owner), binding: binding);
  });

  Future<List<AiProfile>> _read(LocalAccountSnapshot owner) async =>
      (await _rows(owner)).profiles;

  /// 错行不参与选择、授权或取钥；写入其他配置时保留原件，只有明确清除才删除。
  Future<_Rows> _rows(LocalAccountSnapshot owner) async {
    final raw = await _get(owner, AssistantMaterial.profiles);
    final rows = (
      owner: owner,
      original: raw,
      profiles: <AiProfile>[],
      damaged: <Object?>[],
    );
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
      _put(
        rows.owner,
        AssistantMaterial.profiles,
        rows.original,
        jsonEncode([
          for (final profile in rows.profiles)
            profile._encode(tested: testedId == profile.id ? probe : null),
          ...rows.damaged,
        ]),
      );

  /// 只更新发起探测时的连接，不用旧快照回写授权、名称和当前选择。
  Future<void> recordProbe(AiProfile tested, AiProbeRecord probe) => _access((
    owner,
  ) async {
    final rows = await _rows(owner);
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
  });

  Future<void> save(AiProfile profile) => _access((owner) async {
    final rows = await _rows(owner);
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
      consentConfirmed: profile.consentConfirmed,
      probe: resetProbe ? null : profile.probe ?? old?.probe,
    ).._validate();
    if (index == null) {
      profiles.insert(0, saved);
    } else {
      profiles[index] = saved;
    }
    await _write(rows);
  });

  Future<void> select(String id) => _access((owner) async {
    final rows = await _rows(owner);
    final profiles = rows.profiles;
    if (profiles.isNotEmpty && profiles.first.id == id) return;
    profiles.insert(0, profiles.removeAt(_indexOf(profiles, id)));
    await _write(rows);
  });

  Future<void> delete(String id) => _access((owner) async {
    final rows = await _rows(owner);
    rows.profiles.removeAt(_indexOf(rows.profiles, id));
    await _write(rows);
  });

  // 写入空列表，避免配置删除中断后触发整个账号的重置。
  Future<void> clear() => _access((owner) async {
    const slot = AssistantMaterial.profiles;
    final previous = _accounts is DesktopAccountStore
        ? await _get(owner, slot)
        : null;
    await _put(owner, slot, previous, '[]');
  });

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
