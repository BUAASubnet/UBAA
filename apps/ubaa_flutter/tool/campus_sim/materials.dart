import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

import 'config.dart';

/// 独立 Keychain 服务，只处理模拟应用自己的材料。
final class SimKeychain implements SecureMaterialTransport {
  static const _keys = FlutterSecureStorage(
    iOptions: IOSOptions(
      accountName: simulationId,
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
    mOptions: MacOsOptions(
      accountName: simulationId,
      usesDataProtectionKeychain: false,
      accessibility: null,
    ),
  );
  @override
  Future<String?> read(String key) => _keys.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _keys.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _keys.delete(key: key);
  // Darwin 插件以 accountName 限定 kSecAttrService，整组删除只作用于模拟专用服务。
  Future<void> reset() => _keys.deleteAll();
}

/// 模型列表和授权保存在独立 Keychain 中。密钥位只存收件方标识，
/// 读取时换成本次临时票据。切换真实服务时必须重发服务 ID 并清除权限。
final class SimMaterials implements SecureMaterialTransport {
  SimMaterials(this._keys, this._relays, {this.initModels = false});
  final SecureMaterialTransport _keys;
  final List<Map<String, String>> _relays;
  final bool initModels;
  final _opened = <String>{};
  static const _prefix = 'ubaa.material.v2.ai-profiles.v1.';

  String _marker(int index) => '$index:${_relays[index]['recipient']}';

  Map<String, dynamic> _newProfile(int index) {
    final random = Random.secure();
    final relay = _relays[index];
    return {
      'id': List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join(),
      'name': relay['name'],
      'baseUrl': relay['baseUrl'],
      'model': relay['model'],
      'apiKey': _marker(index),
    };
  }

  @override
  Future<String?> read(String key) async {
    final value = await _keys.read(key);
    if (!key.startsWith(_prefix)) return value;
    final first = _opened.add(key);
    final rows = value == null
        ? <Map<String, dynamic>>[]
        : (jsonDecode(value) as List).cast<Map<String, dynamic>>();
    if (first && (value == null || initModels && rows.isEmpty)) {
      rows.addAll(List.generate(_relays.length, _newProfile));
    } else if (value == null) {
      return null;
    }
    for (var i = 0; i < rows.length; i++) {
      final slot = _slot(rows[i]);
      if (rows[i]['apiKey'] != _marker(slot)) {
        rows[i] = _newProfile(slot);
      } else {
        rows[i]['baseUrl'] = _relays[slot]['baseUrl'];
      }
    }
    final stored = jsonEncode(rows);
    if (stored != value) await _keys.write(key, stored);
    for (final row in rows) {
      row['apiKey'] = _relays[_slot(row)]['apiKey'];
    }
    return jsonEncode(rows);
  }

  int _slot(Map<String, dynamic> row) =>
      int.parse((row['apiKey'] as String).split(':').first);

  @override
  Future<void> write(String key, String value) async {
    if (!key.startsWith(_prefix)) return _keys.write(key, value);
    final rows = (jsonDecode(value) as List).cast<Map<String, dynamic>>();
    for (final row in rows) {
      final slot = _relays.indexWhere(
        (r) => r['baseUrl'] == row['baseUrl'] && r['apiKey'] == row['apiKey'],
      );
      if (slot < 0) throw const SecureMaterialException();
      row['apiKey'] = _marker(slot);
    }
    _opened.add(key);
    await _keys.write(key, jsonEncode(rows));
  }

  @override
  Future<void> delete(String key) async {
    if (key.startsWith(_prefix)) _opened.add(key);
    await _keys.delete(key);
  }
}
