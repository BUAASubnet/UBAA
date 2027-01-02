import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeClient, BridgeSyncStore, ValueDomain;
import 'secure_storage.dart';
import 'account_secret_box.dart';
import 'storage_cutover.dart';

final class _VolatileStorage implements SecureStorageTransport {
  final values = <String, String>{};
  @override
  Future<Map<String, String>> readAll() async => Map.of(values);
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class LocalAccountStore {
  LocalAccountStore(this._storage) : _persistentStorage = _storage;
  LocalAccountStore.ephemeral({
    Future<void> Function()? resetAndroid,
    SecureStorage? persistentStorage,
  }) : _storage = SecureStorage(transport: _VolatileStorage()),
       _persistentStorage = persistentStorage,
       _ephemeral = true,
       _resetAndroid = resetAndroid;
  SecureStorage _storage;
  final SecureStorage? _persistentStorage;
  SecureStorage get storage => _storage;
  bool _ephemeral = false;
  bool get ephemeral => _ephemeral;
  Future<void> Function()? _resetAndroid;
  Future<void> Function()? get resetAndroid => _resetAndroid;

  /// 启动可读但首次登录写入失败时，下一次手动登录使用临时客户端。
  void useMemory(SecureMaterialException failure) {
    detach();
    _storage = SecureStorage(transport: _VolatileStorage());
    _activeAccountId = null;
    _accounts.clear();
    _loaded = true;
    _ephemeral = true;
    if (failure is AndroidKeyInvalidated) {
      _resetAndroid =
          PlatformSecureStorageTransport.resetConfirmedAndroidStorage;
    }
  }

  /// Android 用户确认丢弃不可解密材料后，执行重置并立即切回真实持久安全存储。
  Future<void> resetConfirmedAndroid({Future<void> Function()? cleanup}) async {
    final reset = _resetAndroid;
    if (reset == null) return;
    await reset();
    if (cleanup != null) {
      await cleanup();
    }
    detach();
    _storage = _persistentStorage ?? SecureStorage();
    _accounts.clear();
    _activeAccountId = null;
    _memory.clear();
    _loaded = true;
    _ephemeral = false;
    _resetAndroid = null;
  }

  final _accounts = <LocalAccount>[];
  bool _loaded = false;
  String? _activeAccountId;
  String? get activeAccountId => _activeAccountId;
  int _epoch = 0;
  int get sessionEpoch => _epoch;
  List<LocalAccount> get savedAccounts =>
      ephemeral ? const [] : List.unmodifiable(_accounts);
  LocalAccount? get activeAccount =>
      _accounts.where((a) => a.id == activeAccountId).firstOrNull;
  Future<void> Function(String, {required bool present})? notifySecretChanged;
  void Function(ValueDomain)? onValueChanged;
  void Function()? onMailSecretChanged;
  Future<void> Function(String)? onRevokeSso;
  BridgeSyncStore? _db;
  final _memory = <(String, ValueDomain, String), String>{};
  Map<String, String> initialPrefs = const {};
  AccountSecretBox? _currentSecrets;
  late AccountSecretBox secrets;
  late AiProfileStore profiles;

  Future<void> load() async {
    if (_loaded) return;
    try {
      final index = await AccountSecretBox.readIndex(storage);
      if (_loaded) return;
      _accounts.addAll(index.accounts);
      _activeAccountId = index.active;
      _loaded = true;
      if (activeAccount != null) _epoch++;
    } on SecureMaterialDataException {
      if (_loaded) return;
      try {
        await storage.delete('accounts_index');
      } on Object {
        // 尽力丢弃损坏索引，后续登录将重写有效索引。
      }
      _accounts.clear();
      _activeAccountId = null;
      _loaded = true;
    }
  }

  Future<String?> schoolPassword(String id) =>
      AccountSecretBox.school(storage, id);
  Future<Uint8List> accountKey(String id) =>
      AccountSecretBox.readKey(storage, id);
  Future<void> rejectPassword(
    String id, {
    String? attempted,
    void Function()? onRejected,
  }) async {
    final epoch = sessionEpoch;
    if (attempted != null && await schoolPassword(id) != attempted) return;
    if (epoch != sessionEpoch) return;
    onRejected?.call();
    try {
      await AccountSecretBox.setSchool(storage, id, null);
    } finally {
      if (!ephemeral) await onRevokeSso?.call(id);
    }
  }

  Future<LocalAccount> activate(
    String username,
    String password, {
    String? displayName,
  }) async {
    await load();
    final name = normalizedUsername(username);
    if (name.isEmpty) throw const LocalAccountConflict();
    final old = _accounts
        .where((a) => normalizedUsername(a.username) == name)
        .firstOrNull;
    final random = Random.secure();
    final id =
        old?.id ??
        List.generate(
          16,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
    if (old == null && !ephemeral) {
      await AccountSecretBox.createKey(storage, id);
    }
    final account = await _saveLogin(
      id,
      username,
      password,
      displayName ?? old?.displayName,
    );
    _activeAccountId = id;
    _epoch++;
    return account;
  }

  Future<LocalAccount> updateActiveLogin(
    String id,
    String password, {
    String? displayName,
  }) {
    final current = activeAccount;
    if (current == null || current.id != id) throw const LocalAccountConflict();
    return _saveLogin(
      id,
      current.username,
      password,
      displayName ?? current.displayName,
    );
  }

  Future<LocalAccount> _saveLogin(
    String id,
    String username,
    String password,
    String? displayName,
  ) async {
    final epoch = sessionEpoch;
    final account = LocalAccount(
      id: id,
      username: username.trim(),
      displayName: displayName ?? '',
      lastActiveAt: DateTime.now().millisecondsSinceEpoch,
    );
    if (password.isNotEmpty) {
      await AccountSecretBox.setSchool(storage, id, password);
    }
    if (epoch != sessionEpoch) throw const LocalAccountConflict();
    final next = [account, ..._accounts.where((a) => a.id != id)];
    await AccountSecretBox.writeIndex(storage, id, next);
    if (epoch != sessionEpoch) throw const LocalAccountConflict();
    _accounts
      ..clear()
      ..addAll(next);
    return account;
  }

  // Bridge 重新授权会撤销旧账号凭据。复用同一 UserDb 连接，保留在途调用持有的句柄。
  void refreshDatabaseAuthorization(BridgeClient client) {
    _db = _db?.bindClient(client: client);
  }

  void _bind({BridgeClient? client}) {
    if (client != null && !ephemeral) {
      final db = BridgeSyncStore.fromClient(client: client);
      _db?.dispose();
      _db = db;
    }

    final box = AccountSecretBox(this);
    _currentSecrets = box;
    secrets = box;
    profiles = AiProfileStore(secrets);
  }

  Future<void> attach(
    LocalAccount account, {
    required Map<String, String> initialPrefs,
    BridgeClient? client,
  }) async {
    if (activeAccountId != account.id) throw const LocalAccountConflict();

    this.initialPrefs = initialPrefs;
    _bind(client: client);
    if (!ephemeral) {
      await StorageCutover.consume(
        storage,
        account.username,
        secrets.importLegacy,
      );
    }
  }

  void detach() {
    _epoch++;
    _currentSecrets = null;
    _db?.dispose();
    _db = null;
    initialPrefs = const {};
    notifySecretChanged = null;
    onValueChanged = null;
    onMailSecretChanged = null;
  }

  Future<void> recordSecret(String key, bool present) async {
    final notify = notifySecretChanged;
    if (notify != null) {
      await notify(key, present: present);
    } else {
      await _db?.recordSecretChanged(
        key: key,
        present: present,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
  }

  Future<void> signOut() async {
    final id = activeAccountId;
    final db = _db;
    final oldSecrets = _currentSecrets;
    _db = null;
    detach();
    _activeAccountId = null;
    if (ephemeral && id != null) {
      db?.dispose();
      await removeAccount(id);
      return;
    }
    (Object, StackTrace)? keyDeleteFailure;
    try {
      if (id != null) {
        if (oldSecrets != null && oldSecrets.hasPending) {
          try {
            await oldSecrets.drainPending();
          } on Object {
            // 在途密钥编辑被会话失效中止后继续执行最终删除。
          }
        }
        await Future.wait([
          _bumpGeneration(
            id,
            db,
            logout: true,
          ).then<void>((_) {}).catchError((Object _) {}),
          AccountSecretBox.deleteNotificationKey(storage, id).catchError((
            Object error,
            StackTrace stack,
          ) {
            keyDeleteFailure ??= (error, stack);
          }),
        ]);
      }
    } finally {
      db?.dispose();
    }
    await AccountSecretBox.writeIndex(storage, null, _accounts);
    if (keyDeleteFailure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<int> _bumpGeneration(
    String id,
    BridgeSyncStore? db, {
    required bool logout,
  }) async {
    const sessionKey = 'notifications.generation';
    const grantKey = 'notifications.grant_generation';
    const domain = ValueDomain.localOnly;
    final epoch = sessionEpoch;
    Future<int> read(String key) async {
      final raw = db == null
          ? _memory[(id, domain, key)]
          : await db.readValue(domain: domain, key: key);
      final value = raw == null ? null : jsonDecode(raw);
      return value is int && value >= 1 ? value : 1;
    }

    final (session, grant) = await (read(sessionKey), read(grantKey)).wait;
    final next = max(session, grant) + 1;
    if (!logout) {
      if (epoch != sessionEpoch) throw const LocalAccountConflict();
      await writeValue(grantKey, next, domain: domain);
    } else if (db == null) {
      _memory[(id, domain, sessionKey)] = jsonEncode(next);
    } else {
      // 退出时当前账号已解绑，使用退出前保留的数据库。
      await db.writeValue(
        domain: domain,
        key: sessionKey,
        valueJson: jsonEncode(next),
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
    return next;
  }

  Future<void> removeAccount(String id) async {
    if (!_accounts.any((a) => a.id == id)) throw const LocalAccountConflict();
    final removingActive = _activeAccountId == id;
    final nextActive = removingActive ? null : _activeAccountId;
    if (removingActive) detach();
    await AccountSecretBox.remove(storage, id);
    final next = _accounts.where((a) => a.id != id).toList();
    await AccountSecretBox.writeIndex(storage, nextActive, next);
    if (removingActive) _activeAccountId = null;
    _accounts.removeWhere((a) => a.id == id);
    _memory.removeWhere((k, _) => k.$1 == id);
  }

  String get _id => activeAccountId ?? (throw const LocalAccountConflict());
  Future<Object?> readValue(
    String key, {
    ValueDomain domain = ValueDomain.preferences,
  }) async {
    final id = _id;
    final db = _db;
    final epoch = sessionEpoch;
    final raw = db == null
        ? _memory[(id, domain, key)]
        : await db.readValue(domain: domain, key: key);
    if (epoch != sessionEpoch) throw const LocalAccountConflict();
    return raw == null ? null : jsonDecode(raw);
  }

  Future<Map<String, String>> listValues(ValueDomain domain) async {
    final id = _id;
    final db = _db;
    if (db != null) {
      final epoch = sessionEpoch;
      final values = await db.listValues(domain: domain);
      if (epoch != sessionEpoch) throw const LocalAccountConflict();
      return values;
    }
    return {
      for (final e in _memory.entries)
        if (e.key.$1 == id && e.key.$2 == domain) e.key.$3: e.value,
    };
  }

  Future<void> writeValue(
    String key,
    Object? value, {
    ValueDomain domain = ValueDomain.preferences,
  }) async {
    await _writeValue(key, value, domain);
    onValueChanged?.call(domain);
  }

  Future<void> _writeValue(
    String key,
    Object? value,
    ValueDomain domain,
  ) async {
    final id = _id;
    final db = _db;
    final epoch = sessionEpoch;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (db == null) {
      if (value == null) {
        _memory.remove((id, domain, key));
      } else {
        _memory[(id, domain, key)] = jsonEncode(value);
      }
    } else if (value == null) {
      await db.deleteValue(domain: domain, key: key, nowMs: now);
    } else {
      await db.writeValue(
        domain: domain,
        key: key,
        valueJson: jsonEncode(value),
        nowMs: now,
      );
    }
    if (epoch != sessionEpoch) throw const LocalAccountConflict();
  }

  Future<void> _savePreferences(Map<String, Object?> values) async {
    await Future.wait([
      for (final entry in values.entries)
        _writeValue(entry.key, entry.value, ValueDomain.preferences),
    ]);
    onValueChanged?.call(ValueDomain.preferences);
  }

  Future<int> mailBindingEpoch() async => _db?.mailBindingEpoch() ?? 0;

  Map<String, String> initialPlaces(Set<String> allowed) {
    final places = <String, String>{};
    for (final group in ['classroom', 'libbook']) {
      final raw = initialPrefs['places.$group'];
      if (raw == null) continue;
      try {
        final entries = jsonDecode(raw);
        if (entries is Map) {
          for (final e in entries.entries) {
            final key = '$group.${e.key}';
            if (allowed.contains(key) && e.value is String) {
              places[key] = e.value;
            }
          }
        }
      } on FormatException {
        continue;
      }
    }
    try {
      if (jsonDecode(initialPrefs['home_shortcuts'] ?? 'null')
          case final String shortcuts) {
        places['home.shortcuts'] = shortcuts;
      }
    } on FormatException {
      // 快捷入口损坏时仍恢复其他地点。
    }
    return places;
  }

  Future<void> savePlace(String key, Map<String, String> places) {
    if (key == 'home.shortcuts') {
      return writeValue('home_shortcuts', places[key]);
    }
    final group = key.split('.').first;
    return writeValue('places.$group', {
      for (final e in places.entries)
        if (e.key.startsWith('$group.'))
          e.key.substring(group.length + 1): e.value,
    });
  }

  Future<List<FeatureId>> readRecentFeatures() async {
    final value = await readValue(
      'recent_features',
      domain: ValueDomain.localOnly,
    );
    return value == null ? [] : _recent(value);
  }

  Future<void> saveRecentFeatures(List<FeatureId> features) => writeValue(
    'recent_features',
    features.toSet().take(4).map((f) => f.name).toList(),
    domain: ValueDomain.localOnly,
  );
  Future<SystemCalendarSyncSettings> readCalendar() async {
    final value = await readValue(
      'system_calendar',
      domain: ValueDomain.localOnly,
    );
    return value == null
        ? const SystemCalendarSyncSettings()
        : _calendar(value);
  }

  Future<void> writeCalendar(SystemCalendarSyncSettings value) =>
      writeValue('system_calendar', {
        'enabled': value.enabled,
        'sources': value.sources.map((s) => s.name).toList()..sort(),
        'includeCompleted': value.includeCompleted,
        'calendarId': value.calendarId,
      }, domain: ValueDomain.localOnly);
  Future<CgyyReservationDefaults?> readCgyy() async {
    final value = await readValue(
      'cgyy_defaults',
      domain: ValueDomain.privatePreferences,
    );
    return value == null ? null : _cgyy(value);
  }

  Future<void> saveCgyy(CgyyReservationDefaults value) => writeValue(
    'cgyy_defaults',
    _encodeCgyy(value),
    domain: ValueDomain.privatePreferences,
  );
  YgdkReminderSettings initialReminder() => _parseReminder(initialPrefs);

  Future<YgdkReminderSettings> readReminder() async {
    final data = await listValues(ValueDomain.preferences);
    return _parseReminder(data);
  }

  static YgdkReminderSettings _parseReminder(Map<String, String> data) {
    Object? get(String key) {
      final raw = data['reminders.$key'];
      if (raw == null) return null;
      try {
        return jsonDecode(raw);
      } on FormatException {
        return null;
      }
    }

    return YgdkReminderSettings(
      enabled: get('enabled') is bool
          ? get('enabled')! as bool
          : const YgdkReminderSettings().enabled,
      manualEnabled: get('manual_enabled') is bool
          ? get('manual_enabled')! as bool
          : null,
      weekDoneKey: get('week_done_key') is String
          ? get('week_done_key')! as String
          : null,
      termDoneKey: get('term_done_key') is String
          ? get('term_done_key')! as String
          : null,
    );
  }

  Future<void> saveReminder(YgdkReminderSettings v) => _savePreferences({
    'reminders.enabled': v.enabled,
    'reminders.manual_enabled': v.manualEnabled,
    'reminders.week_done_key': v.weekDoneKey,
    'reminders.term_done_key': v.termDoneKey,
  });

  Future<List<String>> readMailMutedSenders() async {
    final value = await readValue(
      'mail_muted_senders',
      domain: ValueDomain.privatePreferences,
    );
    return value == null ? const [] : normalizeMailMutedSenders(value as List);
  }

  Future<void> saveMailMutedSenders(Iterable<String> senders) => writeValue(
    'mail_muted_senders',
    normalizeMailMutedSenders(senders),
    domain: ValueDomain.privatePreferences,
  );

  Future<OnboardingHints> readOnboardingHints() async {
    final (notif, cloud) = await (
      readValue(
        'hints.notif_permission_dismissed',
        domain: ValueDomain.localOnly,
      ),
      readValue(
        'hints.cloud_sync_nudge_dismissed',
        domain: ValueDomain.localOnly,
      ),
    ).wait;
    return OnboardingHints(
      notifPermissionDismissed: notif == true,
      cloudSyncNudgeDismissed: cloud == true,
    );
  }

  Future<void> dismissNotifPermission() => writeValue(
    'hints.notif_permission_dismissed',
    true,
    domain: ValueDomain.localOnly,
  );
  Future<void> dismissCloudSyncNudge() => writeValue(
    'hints.cloud_sync_nudge_dismissed',
    true,
    domain: ValueDomain.localOnly,
  );

  Future<bool> markNotificationPermissionPrompted() async {
    const key = 'notifications.permission_prompted';
    if (await readValue(key, domain: ValueDomain.localOnly) == true) {
      return false;
    }
    await writeValue(key, true, domain: ValueDomain.localOnly);
    return true;
  }

  Future<String> ensureIssueScope(String fallback) async {
    const key = 'diagnostics.issue_scope';
    final value = await readValue(key, domain: ValueDomain.localOnly);
    if (value is String && RegExp(r'^local-[a-z0-9-]{1,64}$').hasMatch(value)) {
      return value;
    }
    await writeValue(key, fallback, domain: ValueDomain.localOnly);
    return fallback;
  }

  Future<NotificationSettings> readNotificationSettings() async {
    final value = await readValue(
      'notifications.settings',
      domain: ValueDomain.localOnly,
    );
    return NotificationSettings.fromJson(value);
  }

  Future<void> saveNotificationSettings(NotificationSettings value) =>
      writeValue(
        'notifications.settings',
        value.toJson(),
        domain: ValueDomain.localOnly,
      );

  Future<int> readNotificationGeneration() async {
    final value = await readValue(
      'notifications.generation',
      domain: ValueDomain.localOnly,
    );
    return value is int && value >= 1 ? value : 1;
  }

  Future<int> bumpBackgroundGrantGeneration() =>
      _bumpGeneration(_id, _db, logout: false);

  Future<void> clearNotificationKey(String id) async {
    if (ephemeral) return;
    await AccountSecretBox.deleteNotificationKey(storage, id);
  }

  Future<BykcCourseFilters?> readBykcFilters() async {
    final values = await listValues(ValueDomain.preferences);
    if (!values.containsKey('bykc.statuses')) return null;
    return _filters({
      for (final key in [
        'statuses',
        'categories',
        'campuses',
        'hide_agenda_conflicts',
      ])
        if (values['bykc.$key'] case final raw?) key: jsonDecode(raw),
    });
  }

  Future<void> saveBykcFilters(BykcCourseFilters value) => _savePreferences({
    for (final e in _encodeFilters(value).entries)
      'bykc.${e.key}': value.isDefault ? null : e.value,
  });

  static SystemCalendarSyncSettings _calendar(Object? value) {
    if (value is! Map<String, dynamic> ||
        value['enabled'] is! bool ||
        value['includeCompleted'] is! bool ||
        value['sources'] is! List ||
        (value['calendarId'] != null && value['calendarId'] is! String)) {
      throw const FormatException('系统日历同步设置无效');
    }
    final sources = <SystemCalendarSource>{};
    for (final raw in value['sources'] as List) {
      if (raw is! String) throw const FormatException('系统日历来源无效');
      for (final candidate in SystemCalendarSource.values) {
        if (candidate.name == raw) {
          sources.add(candidate);
          break;
        }
      }
    }
    return SystemCalendarSyncSettings(
      enabled: value['enabled'] as bool,
      sources: sources,
      includeCompleted: value['includeCompleted'] as bool,
      calendarId: value['calendarId'] as String?,
    );
  }

  static CgyyReservationDefaults _cgyy(Object? value) {
    if (value is! Map<String, dynamic>) throw const FormatException();
    String text(String field) => switch (value[field]) {
      final String s => s,
      null => '',
      _ => throw const FormatException(),
    };
    bool flag(String field) => switch (value[field]) {
      final bool b => b,
      null => false,
      _ => throw const FormatException(),
    };
    final purpose = value['purposeType'];
    if (purpose != null && (purpose is! int || purpose <= 0)) {
      throw const FormatException();
    }
    return CgyyReservationDefaults(
      phone: text('phone'),
      theme: text('theme'),
      purposeType: purpose as int?,
      joinerNum: text('joinerNum'),
      activityContent: text('activityContent'),
      joiners: text('joiners'),
      isPhilosophySocialSciences: flag('philosophy'),
      isOffSchoolJoiner: flag('offSchool'),
    );
  }

  static Object _encodeCgyy(CgyyReservationDefaults value) => {
    'phone': value.phone,
    'theme': value.theme,
    'purposeType': value.purposeType,
    'joinerNum': value.joinerNum,
    'activityContent': value.activityContent,
    'joiners': value.joiners,
    'philosophy': value.isPhilosophySocialSciences,
    'offSchool': value.isOffSchoolJoiner,
  };

  static List<FeatureId> _recent(Object? value) {
    if (value is! List || value.any((v) => v is! String)) {
      throw const FormatException('功能访问记录格式无效');
    }
    final byName = {for (final f in FeatureId.values) f.name: f};
    // 忽略后续版本移除的入口，并保留已知入口的原始顺序。
    return List.unmodifiable(
      value.map((v) => byName[v]).whereType<FeatureId>().toSet().take(4),
    );
  }

  static BykcCourseFilters _filters(Object? value) {
    if (value is! Map<String, dynamic> ||
        value.keys.any(
          (key) => !{
            'statuses',
            'categories',
            'campuses',
            'hide_agenda_conflicts',
          }.contains(key),
        ) ||
        (value.containsKey('hide_agenda_conflicts') &&
            value['hide_agenda_conflicts'] is! bool)) {
      throw const FormatException();
    }
    List<String> strings(String field) {
      final items = value[field];
      if (items is! List || items.any((item) => item is! String)) {
        throw const FormatException();
      }
      return items.cast<String>();
    }

    final statuses = <BykcCourseStatus>[];
    for (final name in strings('statuses')) {
      final matches = BykcCourseStatus.values.where((s) => s.name == name);
      if (matches.isEmpty) throw const FormatException();
      statuses.add(matches.single);
    }
    try {
      return BykcCourseFilters(
        statuses: statuses,
        categories: strings('categories'),
        campuses: strings('campuses'),
        hideAgendaConflicts: value['hide_agenda_conflicts'] as bool? ?? false,
      );
    } on ArgumentError {
      throw const FormatException();
    }
  }

  static Map<String, Object> _encodeFilters(BykcCourseFilters value) => {
    'statuses': [
      for (final s in BykcCourseStatus.values)
        if (value.statuses.contains(s)) s.name,
    ],
    'categories': value.categories.toList()..sort(),
    'campuses': value.campuses.toList()..sort(),
    'hide_agenda_conflicts': value.hideAgendaConflicts,
  };
}
