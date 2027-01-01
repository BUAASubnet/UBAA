import 'dart:convert';
import 'dart:math';

import 'package:ubaa_app/ai_endpoint.dart';
import 'package:ubaa_app/domain.dart' show AiProbeRecord;

import 'account_state.dart';
import 'material/secure_material_core.dart';

/// 包含模型密钥的本机配置。向界面传递展示字段时应排除密钥。
final class AiProfile {
  const AiProfile({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.model,
    required this.apiKey,
    this.consentConfirmed = false,
    AiDialect? dialect,
    this.protocol = AiProtocol.openAiChat,
    this.protocolLocked = false,
    this.reasoningEffort = AiReasoningEffort.auto,
    this.probe,
    this.webSearchDisabled = false,
  }) : dialectSetting = dialect;

  final AiProtocol protocol;
  final bool protocolLocked;
  final String id;
  final String name;
  final String baseUrl;
  final String model;
  final String apiKey;
  final bool consentConfirmed;
  final AiDialect? dialectSetting;
  AiDialect get dialect => dialectSetting ?? AiDialect.auto;
  final AiReasoningEffort reasoningEffort;
  final AiProbeRecord? probe;
  final bool webSearchDisabled;

  AiProfile withWebSearchDisabled() => AiProfile(
    id: id,
    name: name,
    baseUrl: baseUrl,
    model: model,
    apiKey: apiKey,
    consentConfirmed: consentConfirmed,
    dialect: dialectSetting,
    protocol: protocol,
    protocolLocked: protocolLocked,
    reasoningEffort: reasoningEffort,
    probe: probe,
    webSearchDisabled: true,
  );

  bool _matchesConnection(AiProfile tested, AiProtocol nextProtocol) =>
      sameAiRecipient(
        baseUrl,
        tested.baseUrl,
        previous: protocol,
        protocol: nextProtocol,
      ) &&
      apiKey == tested.apiKey &&
      model == tested.model &&
      dialect == tested.dialect;

  /// 保存与试连采用同一规则。只有原接收方可沿用原密钥，本机可不提供密钥。
  static String resolveKey(
    AiProfile? saved,
    String address,
    String? input, {
    AiProtocol? protocol,
  }) {
    final supplied = input?.trim() ?? '';
    final same =
        saved != null &&
        sameAiRecipient(
          saved.baseUrl,
          address,
          previous: saved.protocol,
          protocol: protocol ?? saved.protocol,
        );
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

  /// 导出可同步的非密钥模板（严格剥离 apiKey / consentConfirmed / probe）。
  Map<String, Object> toSyncTemplate() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'model': model,
    'protocol': protocol.name,
    if (protocolLocked) 'protocolLocked': true,
    'dialect': dialect.name,
    if (reasoningEffort != AiReasoningEffort.auto)
      'reasoningEffort': reasoningEffort.name,
  };

  /// 从同步模板和可选的 E2EE 密钥构造配置；远端新导入或变更连接必须重新确认外发授权并清空探测。
  static AiProfile? fromSyncTemplate(
    Object? rawTemplate, {
    required String apiKey,
    AiProfile? existing,
  }) {
    if (rawTemplate is! Map<String, Object?>) return null;
    final id = rawTemplate['id'];
    final name = rawTemplate['name'];
    final baseUrl = rawTemplate['baseUrl'];
    final model = rawTemplate['model'];
    if (id is! String ||
        name is! String ||
        baseUrl is! String ||
        model is! String) {
      return null;
    }
    final protocol = AiProtocol.values
        .where((item) => item.name == (rawTemplate['protocol'] ?? 'openAiChat'))
        .firstOrNull;
    if (protocol == null) return null;
    final rawDialect = rawTemplate['dialect'];
    final dialect = rawDialect == null
        ? AiDialect.auto
        : AiDialect.values.where((item) => item.name == rawDialect).firstOrNull;
    if (dialect == null) return null;
    final rawReasoning = rawTemplate['reasoningEffort'];
    final reasoningEffort = rawReasoning == null
        ? AiReasoningEffort.auto
        : AiReasoningEffort.values
              .where((item) => item.name == rawReasoning)
              .firstOrNull;
    if (reasoningEffort == null) return null;
    final effectiveKey = apiKey.trim();
    if (!validAiEndpoint(baseUrl) ||
        (effectiveKey.isEmpty && aiEndpointRequiresKey(baseUrl))) {
      return null;
    }
    final sameConnection =
        existing != null &&
        sameAiRecipient(
          existing.baseUrl,
          baseUrl,
          previous: existing.protocol,
          protocol: protocol,
        ) &&
        existing.model == model &&
        existing.protocol == protocol &&
        existing.dialect == dialect &&
        existing.apiKey == effectiveKey;
    final candidate = AiProfile(
      id: id,
      name: name,
      baseUrl: baseUrl,
      model: model,
      apiKey: effectiveKey,
      protocol: protocol,
      protocolLocked: rawTemplate['protocolLocked'] == true,
      dialect: dialect,
      reasoningEffort: reasoningEffort,
      // 强制护栏：远端导入的新配置必须重置 consentConfirmed=false 与 probe=null！
      consentConfirmed: sameConnection ? existing.consentConfirmed : false,
      probe: sameConnection ? existing.probe : null,
      webSearchDisabled: sameConnection ? existing.webSearchDisabled : false,
    );
    try {
      candidate._validate();
      return candidate;
    } on SecureMaterialException {
      return null;
    }
  }

  Map<String, Object> _encode({
    AiProbeRecord? tested,
    AiProtocol? testedProtocol,
  }) => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'model': model,
    'apiKey': apiKey,
    'protocol': (testedProtocol ?? protocol).name,
    if (protocolLocked) 'protocolLocked': true,
    if (webSearchDisabled &&
        (testedProtocol == null || testedProtocol == protocol))
      'webSearchDisabled': true,
    'dialect': dialect.name,
    if (reasoningEffort != AiReasoningEffort.auto)
      'reasoningEffort': reasoningEffort.name,
    if (consentConfirmed) 'consentConfirmed': true,
    if ((tested ?? probe) case final result?)
      'probe': {
        'streaming': result.streaming.name,
        'vision': result.vision.name,
        'reasoning': result.reasoning.name,
        'tools': result.tools.name,
        'nonStreaming': result.nonStreaming,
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
      final protocol = AiProtocol.values
          .where((item) => item.name == (value['protocol'] ?? 'openAiChat'))
          .firstOrNull;
      if (protocol == null) throw const SecureMaterialException();
      final rawDialect = value['dialect'];
      final dialect = rawDialect == null
          ? AiDialect.auto
          : AiDialect.values
                .where((item) => item.name == rawDialect)
                .firstOrNull;
      if (dialect == null) throw const SecureMaterialException();
      final rawReasoning = value['reasoningEffort'];
      final reasoningEffort = rawReasoning == null
          ? AiReasoningEffort.auto
          : AiReasoningEffort.values
                .where((item) => item.name == rawReasoning)
                .firstOrNull;
      if (reasoningEffort == null) throw const SecureMaterialException();
      return AiProfile(
        protocol: protocol,
        protocolLocked: value['protocolLocked'] == true,
        dialect: dialect,
        reasoningEffort: reasoningEffort,
        consentConfirmed: value['consentConfirmed'] == true,
        probe: _probe(value['probe']),
        webSearchDisabled: value['webSearchDisabled'] == true,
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
      'streaming': final streaming,
      'tools': final tools,
      'nonStreaming': bool fallback,
    }) {
      return (
        streaming: _support(streaming),
        tools: _support(tools),
        vision: _support(data['vision']),
        reasoning: _support(data['reasoning']),
        nonStreaming: fallback,
      );
    }
    return null;
  }

  static AiSupport _support(Object? value) => value == true
      ? AiSupport.supported
      : AiSupport.values.where((item) => item.name == value).firstOrNull ??
            AiSupport.unknown;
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
    : _accounts = LocalAccountStateStore(materials);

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

  String _key(AssistantMaterial slot) => switch (slot) {
    AssistantMaterial.profiles => LocalAccountStateStore.aiProfilesKey(
      accountId,
    ),
    AssistantMaterial.enabled => LocalAccountStateStore.aiEnabledKey(accountId),
  };

  Future<String?> _get(LocalAccountSnapshot owner, AssistantMaterial slot) =>
      (_accounts as LocalAccountStateStore).materials.read(_key(slot));

  Future<void> _put(
    LocalAccountSnapshot owner,
    AssistantMaterial slot,
    String? previous,
    String value,
  ) => (_accounts as LocalAccountStateStore).materials.write(_key(slot), value);

  Future<void> validateOwner() => _access((_) async {});

  Future<({bool enabled, bool explicitlyDisabled})> assistantPreference() =>
      _access((owner) async {
        final saved = await _get(owner, AssistantMaterial.enabled);
        if (saved == '0') return (enabled: false, explicitlyDisabled: true);
        if (saved == '1') return (enabled: true, explicitlyDisabled: false);
        return (
          enabled: (await _read(owner)).isNotEmpty,
          explicitlyDisabled: false,
        );
      });

  Future<bool> assistantEnabled() async =>
      (await assistantPreference()).enabled;

  Future<void> setAssistantEnabled(bool enabled) => _access((owner) async {
    await _put(owner, AssistantMaterial.enabled, null, enabled ? '1' : '0');
  });

  Future<List<AiProfile>> load() => _access(_read);

  Future<SharedAccountBinding> _bindOwner(LocalAccountSnapshot owner) =>
      _accounts.bindSnapshot(owner, requireRestore: false);

  Future<SharedAccountBinding> bindOwner() => _access(_bindOwner);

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

  Future<void> _write(
    _Rows rows, {
    String? testedId,
    AiProbeRecord? probe,
    AiProtocol? testedProtocol,
  }) => _put(
    rows.owner,
    AssistantMaterial.profiles,
    rows.original,
    jsonEncode([
      for (final profile in rows.profiles)
        profile._encode(
          tested: testedId == profile.id ? probe : null,
          testedProtocol: testedId == profile.id ? testedProtocol : null,
        ),
      ...rows.damaged,
    ]),
  );

  /// 只更新发起探测时的连接，不用旧快照回写授权、名称和当前选择。
  Future<void> recordProbe(
    AiProfile tested,
    AiProbeRecord probe, {
    AiProtocol? protocol,
  }) => _access((owner) async {
    final rows = await _rows(owner);
    final current = rows.profiles.where((p) => p.id == tested.id).firstOrNull;
    final nextProtocol =
        current != null && !current.protocolLocked && protocol != null
        ? protocol
        : current?.protocol;
    if (current == null ||
        (protocol == null && current.protocol != tested.protocol) ||
        !current._matchesConnection(tested, nextProtocol ?? tested.protocol) ||
        (current.probe == probe && current.protocol == nextProtocol)) {
      return;
    }
    await _write(
      rows,
      testedId: tested.id,
      probe: probe,
      testedProtocol: nextProtocol,
    );
  });

  Future<void> recordWebSearchDisabled(AiProfile tested) =>
      _access((owner) async {
        final rows = await _rows(owner);
        final index = rows.profiles.indexWhere((p) => p.id == tested.id);
        if (index < 0) return;
        final current = rows.profiles[index];
        if (current.webSearchDisabled ||
            current.protocol != tested.protocol ||
            !current._matchesConnection(tested, tested.protocol)) {
          return;
        }
        rows.profiles[index] = current.withWebSearchDisabled();
        await _write(rows);
      });

  Future<void> save(AiProfile profile) => _access((owner) async {
    final rows = await _rows(owner);
    final profiles = rows.profiles;
    final index = profile.id.isEmpty ? null : _indexOf(profiles, profile.id);
    final old = index == null ? null : profiles[index];
    final address = profile.baseUrl.trim();
    final changed =
        old != null &&
        !sameAiRecipient(
          old.baseUrl,
          address,
          previous: old.protocol,
          protocol: profile.protocol,
        );
    final key = AiProfile.resolveKey(
      old,
      address,
      profile.apiKey,
      protocol: profile.protocol,
    );
    final dialect = profile.dialectSetting ?? (changed ? null : old?.dialect);
    final resetProbe =
        old != null &&
        (changed ||
            old.model != profile.model ||
            old.apiKey != key ||
            old.dialect != dialect ||
            (old.protocol != profile.protocol && profile.probe == null));
    final resetWebSearch =
        resetProbe || (old != null && old.protocol != profile.protocol);
    final saved = AiProfile(
      id: old == null || changed ? _newId() : old.id,
      name: profile.name,
      baseUrl: address,
      model: profile.model,
      protocol: profile.protocol,
      protocolLocked: profile.protocolLocked,
      apiKey: key,
      dialect: dialect,
      reasoningEffort: profile.reasoningEffort,
      consentConfirmed: profile.consentConfirmed,
      probe: resetProbe ? null : profile.probe ?? old?.probe,
      webSearchDisabled: !resetWebSearch && (old?.webSearchDisabled ?? false),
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
    await _put(owner, AssistantMaterial.profiles, null, '[]');
  });

  /// 合入来自云端同步的非密钥模板与 E2EE API Key。
  ///
  /// 强制护栏：远端新导入的配置（或连接/模型/密钥变化的已有配置）一律置
  /// `consentConfirmed = false`、`probe = null`，确保首次发送前由用户重新确认外部模型外发。
  Future<int> applySyncedProfiles({
    required Map<String, Map<String, Object?>> templates,
    required Map<String, String> apiKeys,
    Set<String> deletedIds = const {},
  }) => _access((owner) async {
    final rows = await _rows(owner);
    final byId = <String, AiProfile>{for (final p in rows.profiles) p.id: p};
    var changed = 0;
    for (final id in deletedIds) {
      if (byId.remove(id) != null) changed++;
    }
    for (final entry in templates.entries) {
      final id = entry.key;
      if (deletedIds.contains(id)) continue;
      final existing = byId[id];
      final resolvedKey = apiKeys[id] ?? existing?.apiKey ?? '';
      final merged = AiProfile.fromSyncTemplate(
        entry.value,
        apiKey: resolvedKey,
        existing: existing,
      );
      if (merged == null) continue;
      final identicalToExisting =
          existing != null &&
          existing.name == merged.name &&
          existing.baseUrl == merged.baseUrl &&
          existing.model == merged.model &&
          existing.apiKey == merged.apiKey &&
          existing.protocol == merged.protocol &&
          existing.protocolLocked == merged.protocolLocked &&
          existing.dialect == merged.dialect &&
          existing.reasoningEffort == merged.reasoningEffort &&
          existing.consentConfirmed == merged.consentConfirmed &&
          existing.probe == merged.probe;
      if (!identicalToExisting) {
        byId[id] = merged;
        changed++;
      }
    }
    if (changed > 0) {
      final ordered = <AiProfile>[];
      for (final p in rows.profiles) {
        final next = byId.remove(p.id);
        if (next != null) ordered.add(next);
      }
      ordered.addAll(byId.values);
      rows.profiles
        ..clear()
        ..addAll(ordered);
      await _write(rows);
    }
    return changed;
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
