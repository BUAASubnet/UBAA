import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import 'device_preferences.dart';
import 'secure_storage.dart';

String normalizedUsername(String username) => username.trim().toLowerCase();

final class StorageCutover {
  const StorageCutover(this.storage, this.preferences, this.directory);
  final SecureStorage storage;
  final PreferenceValues preferences;
  final String directory;
  static const epochKey = 'flutter.ubaa.storage_epoch';
  static const _legacy = 'ubaa.material.v2.';
  static const _handoff = 'v2_handoff';

  Future<void> ensureEpoch3({String? legacyDir}) async {
    if (directory.isNotEmpty &&
        !Directory(directory).existsSync() &&
        legacyDir != null &&
        Directory(legacyDir).existsSync()) {
      await _moveDesktopData(Directory(legacyDir));
    }
    const oldMirror = 'flutter.ubaa.preferences.adjust_midnight_deadline';
    try {
      if (await preferences.read(oldMirror) != null) {
        await preferences.remove(oldMirror);
      }
    } on Object {
      // 旧版外观投影清理失败不影响账号存储。
    }
    if ((int.tryParse(await preferences.read(epochKey) ?? '') ?? 0) >= 3) {
      return;
    }
    final legacy = {
      for (final e in (await storage.readAll()).entries)
        if (e.key.startsWith(_legacy)) e.key.substring(_legacy.length): e.value,
    };
    final handoff = await _entries(storage);
    void collect(Object? name, Object? id) {
      if (name is! String ||
          name.trim().isEmpty ||
          id is! String ||
          id.isEmpty) {
        return;
      }
      final entry = <String, String>{
        for (final key in ['ai-profiles', 'ai-enabled', 'mail-credential'])
          key: ?legacy['$key.v1.$id'],
      };
      if (entry.isNotEmpty) {
        handoff.putIfAbsent(normalizedUsername(name), () => entry);
      }
    }

    if (legacy['account-state.v1'] case final raw?) {
      try {
        final state = jsonDecode(raw);
        if (state is Map) {
          if (state['owner'] case final Map owner) {
            collect(owner['username'], owner['dataId']);
          }
          if (state['legacyAliases'] case final Map names) {
            names.forEach(collect);
          }
        }
      } on Object {
        // 忽略损坏的旧版状态快照，避免阻断换代完成。
      }
    }
    if (legacy['account-index.v1'] case final raw?) {
      try {
        final index = jsonDecode(raw);
        if (index is Map) {
          if (index['accounts'] case final List accounts) {
            for (final account in accounts) {
              if (account is Map) {
                collect(account['username'], account['id']);
              }
            }
          }
        }
      } on Object {
        // 忽略损坏的旧版账号索引，避免阻断换代完成。
      }
    }
    // 先完整保存交接数据。中断后即使索引已经删除，也能继续清理。
    if (handoff.isNotEmpty) {
      await storage.write(_handoff, jsonEncode(handoff));
    }
    for (final key in legacy.keys) {
      await storage.deleteLegacy('$_legacy$key');
    }
    try {
      for (final key in await preferences.keys()) {
        if (key.startsWith('flutter.ubaa.preferences.v2.')) {
          try {
            await preferences.remove(key);
          } on Object {
            // 忽略单条旧版偏好清理失败，避免阻断写入换代标记。
          }
        }
      }
    } on Object {
      // 忽略偏好枚举失败，继续完成其余清理与换代标记。
    }
    if (directory.isNotEmpty) {
      for (final name in [
        'business-cache',
        'agenda',
        'sync',
        'ai',
        'agenda_sync',
      ]) {
        try {
          final dir = Directory(path.join(directory, name));
          if (await dir.exists()) await dir.delete(recursive: true);
        } on FileSystemException {
          // 忽略单个旧目录清理失败，避免阻断换代完成。
        }
      }
      for (final name in [
        'session.json',
        'business_session.json',
        'ibuaa_ticket.enc',
        'schedule-widgets.enc',
        'schedule-widgets.key',
        'ibuaa_device_id',
        '.session.lock',
        '.business_session.lock',
      ]) {
        try {
          final file = File(path.join(directory, name));
          if (await file.exists()) await file.delete();
        } on FileSystemException {
          // 忽略单个旧文件清理失败，避免阻断换代完成。
        }
      }
    }
    await preferences.write(epochKey, '3');
  }

  // 同一父目录下先准备完整副本，再一次重命名，避免中断后只打开主库而遗漏 WAL。
  Future<void> _moveDesktopData(Directory legacy) async {
    final parent = await Directory(directory).parent.create(recursive: true);
    final staging = await parent.createTemp('.ubaa-');
    try {
      final sources = [
        for (final name in [
          'app_service.sqlite3',
          'app_service.sqlite3-wal',
          'app_service.sqlite3-shm',
          'accounts',
        ])
          if (FileSystemEntity.typeSync(path.join(legacy.path, name)) !=
              FileSystemEntityType.notFound)
            path.join(legacy.path, name),
      ];
      if (sources.isNotEmpty) {
        final result = await Process.run('/bin/cp', [
          '-Rp',
          ...sources,
          staging.path,
        ]);
        if (result.exitCode != 0) throw const FileSystemException('迁移旧版数据失败');
      }
      await staging.rename(directory);
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
    await legacy.delete(recursive: true);
  }

  static Future<Map<String, dynamic>> _entries(SecureStorage storage) async {
    final raw = await storage.read(_handoff);
    if (raw == null) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } on FormatException {
      // 损坏的交接 JSON 将在下文清理后返回空表。
    } on TypeError {
      // 类型异常的交接结构同样丢弃。
    }
    try {
      await storage.delete(_handoff);
    } on Object {
      // 尽力丢弃损坏交接条目。
    }
    return <String, dynamic>{};
  }

  static Future<void> consume(
    SecureStorage storage,
    String username,
    Future<void> Function(Map<String, String>) apply,
  ) async {
    final entries = await _entries(storage);
    final key = normalizedUsername(username);
    if (!entries.containsKey(key)) return;
    if (entries[key] case final Map entry) {
      final payload = <String, String>{
        for (final item in entry.entries)
          if (item.key is String && item.value is String)
            item.key as String: item.value as String,
      };
      if (payload.isNotEmpty) await apply(payload);
    }
    entries.remove(key);
    if (entries.isEmpty) {
      await storage.delete(_handoff);
    } else {
      await storage.write(_handoff, jsonEncode(entries));
    }
  }
}
