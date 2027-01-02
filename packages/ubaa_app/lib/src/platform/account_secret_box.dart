import 'package:flutter/foundation.dart' show mapEquals;
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:ubaa_app/ai_endpoint.dart';
import 'package:ubaa_app/domain.dart' show AiProbeRecord;
import 'package:ubaa_bindings/ubaa_bindings.dart' show ValueDomain;
import 'secure_storage.dart';
import 'local_account_store.dart';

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
      throw const SecureMaterialDataException();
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
          throw const SecureMaterialDataException();
        }
        for (final item in rawAliases) {
          if (item is! String) {
            throw const SecureMaterialDataException();
          }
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
    throw const SecureMaterialDataException();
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

final class LocalAccount {
  const LocalAccount({
    required this.id,
    required this.username,
    this.displayName = '',
    this.lastActiveAt = 0,
  });
  final String id, username, displayName;
  final int lastActiveAt;
  Map<String, Object> toJson() => {
    'id': id,
    'username': username,
    'displayName': displayName,
    'lastActiveAt': lastActiveAt,
  };
  factory LocalAccount.fromJson(Map entry) {
    final id = entry['id'];
    final username = entry['username'];
    final displayName = entry['displayName'];
    final lastActiveAt = entry['lastActiveAt'];
    if (id is! String ||
        id.isEmpty ||
        username is! String ||
        displayName is! String ||
        lastActiveAt is! int) {
      throw const SecureMaterialDataException();
    }
    return LocalAccount(
      id: id,
      username: username,
      displayName: displayName,
      lastActiveAt: lastActiveAt,
    );
  }
}

/// 仅在发起操作的会话内允许读取和更改密钥。
final class AccountSecretBox {
  AccountSecretBox(this.accounts)
    : accountId =
          accounts.activeAccountId ?? (throw const LocalAccountConflict()),
      sessionEpoch = accounts.sessionEpoch;
  Future<void>? _pending;
  bool get hasPending => _pending != null;
  Future<void> drainPending() => _pending ?? Future<void>.value();
  Future<T> _edit<T>(Future<T> Function() action) {
    final prev = _pending;
    final Future<T> next = prev == null
        ? Future<T>.sync(() {
            check();
            return action();
          })
        : prev.then((_) {
            check();
            return action();
          });
    late final Future<void> tail;
    tail = next.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
      if (identical(_pending, tail)) _pending = null;
    });
    _pending = tail;
    return next;
  }

  final LocalAccountStore accounts;
  final String accountId;
  final int sessionEpoch;
  SecureStorage get _storage => accounts.storage;
  void check() {
    if (accounts.activeAccountId != accountId ||
        accounts.sessionEpoch != sessionEpoch) {
      throw const LocalAccountConflict();
    }
  }

  Future<void> validate() async => check();
  Future<Uint8List> key() async {
    check();
    return accounts.accountKey(accountId);
  }

  static Future<({String? active, List<LocalAccount> accounts})> readIndex(
    SecureStorage storage,
  ) async {
    final raw = await storage.read('accounts_index');
    if (raw == null) return (active: null, accounts: <LocalAccount>[]);
    final Object? data;
    try {
      data = jsonDecode(raw);
    } on FormatException {
      throw const SecureMaterialDataException();
    }
    if (data is! Map) {
      throw const SecureMaterialDataException();
    }
    final active = data['activeAccountId'];
    final rawAccounts = data['accounts'];
    if ((active != null && active is! String) || rawAccounts is! List) {
      throw const SecureMaterialDataException();
    }
    return (
      active: active as String?,
      accounts: [
        for (final account in rawAccounts)
          if (account is Map)
            LocalAccount.fromJson(account)
          else
            throw const SecureMaterialDataException(),
      ],
    );
  }

  static Future<void> writeIndex(
    SecureStorage storage,
    String? active,
    List<LocalAccount> accounts,
  ) => storage.write(
    'accounts_index',
    jsonEncode({'activeAccountId': active, 'accounts': accounts}),
  );
  static Future<void> remove(SecureStorage storage, String id) async {
    for (final name in [
      'school_cred',
      'mail_cred',
      'ai_keys',
      'sync_rvk',
      'account_key',
      'notif_key',
    ]) {
      await storage.delete('$name.$id');
    }
  }

  static Future<void> deleteNotificationKey(SecureStorage storage, String id) =>
      storage.delete('notif_key.$id');

  Future<String> readOrCreateNotificationKeyBase64() => _edit(() async {
    check();
    final existing = await _storage.read('notif_key.$accountId');
    check();
    if (existing != null) {
      try {
        if (base64Decode(existing).length == 32) return existing;
      } on FormatException {
        // 损坏密钥将在下方重新生成。
      }
    }
    final random = Random.secure();
    final created = base64Encode(
      List<int>.generate(32, (_) => random.nextInt(256)),
    );
    check();
    await _storage.write('notif_key.$accountId', created);
    check();
    return created;
  });

  /// 仅当当前账号已存在有效的 32 字节通知数据库密钥时返回其副本，不自动创建。
  Future<Uint8List?> readExistingNotificationKeyBytes() => _edit(() async {
    check();
    final existing = await _storage.read('notif_key.$accountId');
    check();
    if (existing == null) return null;
    try {
      final bytes = base64Decode(existing);
      if (bytes.length == 32) return bytes;
    } on FormatException {
      // 损坏密钥视为不可用。
    }
    return null;
  });

  Future<void> clearNotificationKey() => _edit(() async {
    check();
    await _storage.delete('notif_key.$accountId');
    check();
  });

  static Future<Uint8List> readKey(SecureStorage storage, String id) async {
    final raw = await storage.read('account_key.$id');
    if (raw == null) throw const SecureMaterialDataException();
    try {
      final key = base64Decode(raw);
      if (key.length == 32) return key;
    } on FormatException {
      throw const SecureMaterialDataException();
    }
    throw const SecureMaterialDataException();
  }

  static Future<void> createKey(SecureStorage storage, String id) {
    final random = Random.secure();
    return storage.write(
      'account_key.$id',
      base64Encode(List.generate(32, (_) => random.nextInt(256))),
    );
  }

  static Future<String?> school(SecureStorage storage, String id) =>
      storage.read('school_cred.$id');
  static Future<void> setSchool(
    SecureStorage storage,
    String id,
    String? password,
  ) => password == null
      ? storage.delete('school_cred.$id')
      : storage.write('school_cred.$id', password);

  Future<MailCredential?> readMail() => _readMail();

  Future<MailCredential?> _readMail() async {
    check();
    final raw = await _storage.read('mail_cred.$accountId');
    check();
    if (raw == null) return null;
    final Object? data;
    try {
      data = jsonDecode(raw);
    } on FormatException {
      throw const SecureMaterialDataException();
    }
    if (data is! Map) {
      throw const SecureMaterialDataException();
    }
    final aliases = await accounts.readValue(
      'mail_aliases',
      domain: ValueDomain.privatePreferences,
    );
    check();
    return MailCredential._decode({
      ...data.cast<String, Object?>(),
      'aliases': ?aliases,
    });
  }

  Future<void> _saveMail(
    MailCredential credential, {
    bool notify = true,
    bool notifyListeners = true,
  }) async {
    check();
    credential._validate();
    final data = credential._encode();
    final aliases = data.remove('aliases');
    await _storage.write('mail_cred.$accountId', jsonEncode(data));
    check();
    await accounts.writeValue(
      'mail_aliases',
      aliases,
      domain: ValueDomain.privatePreferences,
    );
    if (notify) await _notify('mail_password', true);
    if (notifyListeners) accounts.onMailSecretChanged?.call();
  }

  Future<void> _clearMail({
    bool notify = true,
    bool notifyListeners = true,
  }) async {
    check();
    await _storage.delete('mail_cred.$accountId');
    check();
    await accounts.writeValue(
      'mail_aliases',
      null,
      domain: ValueDomain.privatePreferences,
    );
    if (notify) await _notify('mail_password', false);
    if (notifyListeners) accounts.onMailSecretChanged?.call();
  }

  Future<void> saveMail(MailCredential credential, {bool notify = true}) =>
      _edit(() => _saveMail(credential, notify: notify));

  Future<void> updateAliases(List<String> aliases) => _edit(() async {
    final mail = await _readMail();
    if (mail == null) throw const SecureMaterialDataException();
    await accounts.writeValue(
      'mail_aliases',
      _normalizeAliases(aliases, mail.email),
      domain: ValueDomain.privatePreferences,
    );
    accounts.onMailSecretChanged?.call();
  });

  Future<String?> encodeForSync() async {
    final mail = await _readMail();
    return mail == null ? null : jsonEncode(mail._encode()..remove('aliases'));
  }

  Future<MailCredential> restoreFromSync(
    String raw, {
    List<String>? aliases,
    bool notifyListeners = true,
  }) => _edit(() async {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const SecureMaterialDataException();
    }
    final data = MailCredential._decode(decoded);
    final existing = await _readMail();
    final merged = MailCredential(
      email: data.email,
      password: data.password,
      aliases: aliases ?? existing?.aliases ?? const [],
    );
    await _saveMail(merged, notify: false, notifyListeners: notifyListeners);
    return merged;
  });

  Future<void> clearMail({bool notify = true, bool notifyListeners = true}) =>
      _edit(() => _clearMail(notify: notify, notifyListeners: notifyListeners));

  /// 仅当当前持久化的邮箱凭据仍与失效凭据一致（或未指定期望值）时清除，
  /// 避免旧代次认证失败误删云端刚拉取的新密码并推送破坏性墓碑。
  Future<bool> clearMailIfMatches({
    String? email,
    String? password,
    bool notify = true,
  }) => _edit(() async {
    final current = await _readMail();
    if (current == null) return false;
    if (email != null &&
        password != null &&
        (current.email.toLowerCase() != email.trim().toLowerCase() ||
            current.password != password)) {
      return false;
    }
    await _clearMail(notify: notify);
    return true;
  });

  Future<void> _notify(String key, bool present) async {
    check();
    await accounts.recordSecret(key, present);
  }

  static String _validateRvkBase64(String rvkBase64) {
    final trimmed = rvkBase64.trim();
    if (trimmed.isEmpty) throw const SecureMaterialDataException();
    try {
      final bytes = base64Decode(trimmed);
      if (bytes.length != 32) {
        throw const SecureMaterialDataException();
      }
    } on FormatException {
      throw const SecureMaterialDataException();
    }
    return trimmed;
  }

  Future<String?> readRvk() async {
    check();
    final raw = await _storage.read('sync_rvk.$accountId');
    check();
    return raw == null ? null : _validateRvkBase64(raw);
  }

  Future<void> writeRvk(String value) {
    check();
    return _storage.write('sync_rvk.$accountId', _validateRvkBase64(value));
  }

  Future<void> clearRvk() {
    check();
    return _storage.delete('sync_rvk.$accountId');
  }

  Future<Map<String, String>> _keys() async {
    check();
    final raw = await _storage.read('ai_keys.$accountId');
    check();
    try {
      return Map<String, String>.from(jsonDecode(raw ?? '{}') as Map);
    } on Object {
      throw const SecureMaterialDataException();
    }
  }

  Future<List<Object?>> _loadProfiles() async {
    final keys = await _keys();
    final items =
        await accounts.readValue('ai_profiles', domain: ValueDomain.localOnly)
            as List? ??
        [];
    check();
    return [
      for (final item in items)
        if (item is Map)
          {...item.cast<String, dynamic>(), 'apiKey': keys[item['id']] ?? ''}
        else
          item,
    ];
  }

  Future<void> _writeProfiles(List<Object?> items, {bool notify = true}) async {
    final previous = await _keys();
    final keys = <String, String>{};
    final clean = <Map<String, dynamic>>[];
    for (final item in items.whereType<Map>()) {
      final row = Map<String, dynamic>.from(item);
      final key = row.remove('apiKey');
      if (row['id'] case final String id) {
        if (key is String && key.isNotEmpty) keys[id] = key;
        clean.add(row);
      }
    }
    if (!mapEquals(previous, keys)) {
      if (keys.isEmpty) {
        await _storage.delete('ai_keys.$accountId');
      } else {
        await _storage.write('ai_keys.$accountId', jsonEncode(keys));
      }
    }
    check();
    await accounts.writeValue(
      'ai_profiles',
      clean,
      domain: ValueDomain.localOnly,
    );
    if (!notify) return;
    for (final id in {...previous.keys, ...keys.keys}) {
      if (previous[id] != keys[id]) {
        await _notify('ai_api_key.$id', keys.containsKey(id));
      }
    }
  }

  Future<void> importLegacy(Map<String, String> data) async {
    Future<void> isolate(Future<void> Function() step) async {
      try {
        await step();
      } on LocalAccountConflict {
        rethrow;
      } on SecureMaterialException catch (error) {
        if (error.isStorageUnavailable) rethrow;
      } on FormatException {
        // 丢弃损坏的旧版交接载荷，避免阻断登录或触发临时模式。
      } on TypeError {
        // 丢弃类型不匹配的旧版交接载荷。
      }
    }

    if (data['mail-credential'] case final raw?) {
      await isolate(() async {
        await saveMail(MailCredential._decode(jsonDecode(raw)));
      });
    }
    if (data['ai-profiles'] case final raw?) {
      await isolate(() async {
        final decoded = jsonDecode(raw);
        if (decoded is! List) return;
        final seen = <String>{};
        final duplicates = <String>{};
        for (final item in decoded) {
          if (item case {'id': String id} when !seen.add(id)) {
            duplicates.add(id);
          }
        }
        var hasValid = false;
        for (final item in decoded) {
          try {
            final profile = AiProfile._decode(item);
            if (!duplicates.contains(profile.id)) {
              hasValid = true;
              break;
            }
          } on SecureMaterialException {
            // 跳过单条损坏配置。
          }
        }
        if (!hasValid) return;
        await _edit(() async {
          await _writeProfiles(decoded);
          final profiles = await accounts.profiles.load();
          for (final profile in profiles) {
            check();
            await accounts.writeValue(
              'ai_template.${profile.id}',
              profile.toSyncTemplate(),
            );
          }
        });
      });
    }
    if (data['ai-enabled'] case final raw?) {
      await isolate(() async {
        await accounts.writeValue(
          'ai_enabled',
          raw == '1',
          domain: ValueDomain.localOnly,
        );
      });
    }
  }
}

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
      throw const SecureMaterialDataException();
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
      throw const SecureMaterialDataException();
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
      if (protocol == null) throw const SecureMaterialDataException();
      final rawDialect = value['dialect'];
      final dialect = rawDialect == null
          ? AiDialect.auto
          : AiDialect.values
                .where((item) => item.name == rawDialect)
                .firstOrNull;
      if (dialect == null) throw const SecureMaterialDataException();
      final rawReasoning = value['reasoningEffort'];
      final reasoningEffort = rawReasoning == null
          ? AiReasoningEffort.auto
          : AiReasoningEffort.values
                .where((item) => item.name == rawReasoning)
                .firstOrNull;
      if (reasoningEffort == null) throw const SecureMaterialDataException();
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
    throw const SecureMaterialDataException();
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
  List<AiProfile> profiles,
  List<Object?> damaged,
  Map<String, String> previous,
});

final class AiProfileStore {
  AiProfileStore(this.box);
  final AccountSecretBox box;
  String get accountId => box.accountId;
  Future<void> validateOwner() => box.validate();
  Future<({bool enabled, bool explicitlyDisabled})>
  assistantPreference() async {
    box.check();
    final saved = await box.accounts.readValue(
      'ai_enabled',
      domain: ValueDomain.localOnly,
    );
    box.check();
    return (
      enabled: saved == null ? (await load()).isNotEmpty : saved == true,
      explicitlyDisabled: saved == false,
    );
  }

  Future<bool> assistantEnabled() async =>
      (await assistantPreference()).enabled;
  Future<void> setAssistantEnabled(bool enabled) {
    box.check();
    return box.accounts.writeValue(
      'ai_enabled',
      enabled,
      domain: ValueDomain.localOnly,
    );
  }

  Future<List<AiProfile>> load() async => (await _rows()).profiles;
  Future<({List<AiProfile> profiles, AccountSecretBox binding})>
  loadBound() async => (profiles: await load(), binding: box);
  Future<_Rows> _rows() async {
    final items = await box._loadProfiles();
    final rows = (
      profiles: <AiProfile>[],
      damaged: <Object?>[],
      previous: <String, String>{},
    );
    final seen = <String>{};
    final duplicates = <String>{};
    for (final item in items) {
      if (item case {'id': String id} when !seen.add(id)) duplicates.add(id);
    }
    for (final item in items) {
      try {
        final profile = AiProfile._decode(item);
        if (duplicates.contains(profile.id)) {
          throw const SecureMaterialDataException();
        }
        rows.profiles.add(profile);
        rows.previous[profile.id] = jsonEncode(profile.toSyncTemplate());
      } on SecureMaterialException {
        rows.damaged.add(item);
      }
    }
    if (items.isNotEmpty && rows.profiles.isEmpty) {
      throw const SecureMaterialDataException();
    }
    return rows;
  }

  Future<void> _write(
    _Rows rows, {
    String? testedId,
    AiProbeRecord? probe,
    AiProtocol? testedProtocol,
    bool notify = true,
  }) async {
    await box._writeProfiles([
      for (final profile in rows.profiles)
        profile._encode(
          tested: testedId == profile.id ? probe : null,
          testedProtocol: testedId == profile.id ? testedProtocol : null,
        ),
      ...rows.damaged,
    ], notify: notify);
    if (!notify) return;
    for (final profile in rows.profiles) {
      box.check();
      final template = profile.toSyncTemplate();
      if (rows.previous.remove(profile.id) != jsonEncode(template)) {
        await box.accounts.writeValue('ai_template.${profile.id}', template);
      }
    }
    for (final removed in rows.previous.keys) {
      box.check();
      await box.accounts.writeValue('ai_template.$removed', null);
    }
  }

  /// 只更新发起探测时的连接，不用旧快照回写授权、名称和当前选择。
  Future<void> recordProbe(
    AiProfile tested,
    AiProbeRecord probe, {
    AiProtocol? protocol,
  }) => box._edit(() async {
    final rows = await _rows();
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

  Future<void> recordWebSearchDisabled(AiProfile tested) => box._edit(() async {
    final rows = await _rows();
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

  Future<void> save(AiProfile profile) => box._edit(() async {
    final rows = await _rows();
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

  Future<void> select(String id) => box._edit(() async {
    final rows = await _rows();
    final profiles = rows.profiles;
    if (profiles.isNotEmpty && profiles.first.id == id) return;
    profiles.insert(0, profiles.removeAt(_indexOf(profiles, id)));
    await _write(rows);
  });

  Future<void> delete(String id) => box._edit(() async {
    final rows = await _rows();
    rows.profiles.removeAt(_indexOf(rows.profiles, id));
    await _write(rows);
  });

  Future<void> clear() => box._edit(() async {
    final keys = await box.accounts.listValues(ValueDomain.preferences);
    await box._writeProfiles([]);
    for (final key in keys.keys.where(
      (key) => key.startsWith('ai_template.'),
    )) {
      box.check();
      await box.accounts.writeValue(key, null);
    }
  });

  /// 合入来自云端同步的非密钥模板与 E2EE API Key。
  ///
  /// 强制护栏：远端新导入的配置（或连接/模型/密钥变化的已有配置）一律置
  /// `consentConfirmed = false`、`probe = null`，确保首次发送前由用户重新确认外部模型外发。
  Future<int> applySyncedProfiles({
    required Map<String, Map<String, Object?>> templates,
    required Map<String, String> apiKeys,
    Set<String> deletedIds = const {},
  }) => box._edit(() async {
    final rows = await _rows();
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
          existing.probe == merged.probe &&
          existing.webSearchDisabled == merged.webSearchDisabled;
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
      await _write(rows, notify: false);
    }
    return changed;
  });

  static int _indexOf(List<AiProfile> profiles, String id) {
    final index = profiles.indexWhere((p) => p.id == id);
    if (index < 0) throw const SecureMaterialDataException();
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
