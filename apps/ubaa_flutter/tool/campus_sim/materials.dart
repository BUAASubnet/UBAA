import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

import 'config.dart';

/// 独立 Keychain 服务，只处理模拟应用自己的材料。
final class SimKeychain implements SecureMaterialTransport {
  SimKeychain._(String service, this._notice)
    : _keys = FlutterSecureStorage(
        iOptions: IOSOptions(
          accountName: service,
          accessibility: KeychainAccessibility.first_unlock_this_device,
        ),
        mOptions: MacOsOptions(
          accountName: service,
          usesDataProtectionKeychain: false,
          accessibility: null,
        ),
      );

  final FlutterSecureStorage _keys;
  final ValueNotifier<String?>? _notice;
  static const failure = '模拟校园无法访问钥匙串。请检查系统授权，按 Ctrl+C 退出后重试。';
  static const missing = '无法确认此目录的模拟钥匙串。保留原目录；仅在确认放弃旧模拟数据后使用 --reset';

  /// 文件只记录目录归属和随机服务后缀。旧版共享服务不属于任何单一目录。
  static Future<SimKeychain> prepareMac(
    Directory root,
    Uri campus, {
    required bool reset,
    required ValueNotifier<String?> notice,
  }) async {
    await root.create(recursive: true);
    final owner = await root.resolveSymbolicLinks();
    final marker = File('${root.path}/.campus-keychain');
    String? id;
    if (await marker.exists()) {
      try {
        final data = jsonDecode(await marker.readAsString());
        if (data case {'directory': String path, 'id': String suffix}) {
          if (path == owner && RegExp(r'^[a-f0-9]{32}$').hasMatch(suffix)) {
            id = suffix;
          }
        }
      } on FormatException {
        // 标识损坏时不能确定旧服务归属。
      }
    }
    if (reset && id != null) {
      await SimKeychain._('$simulationId.$id', notice)._clear();
      id = null;
    } else if (!reset && id == null && !await root.list().isEmpty) {
      throw StateError(missing);
    }
    await prepareCampus(root, campus, reset: reset);
    if (id == null) {
      final random = Random.secure();
      id = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      await marker.writeAsString(
        jsonEncode({'directory': owner, 'id': id}),
        flush: true,
      );
    }
    return SimKeychain._('$simulationId.$id', notice);
  }

  // 只提示等待，不取消、重发或替用户接受系统授权。
  Future<T> _perform<T>(Future<T> Function() operation) async {
    final notice = _notice;
    if (notice == null) return operation();
    final timer = Timer(const Duration(seconds: 2), () {
      notice.value = '正在等待 macOS 钥匙串。若出现系统提示，请核对模拟校园应用后自行决定是否允许。可按 Ctrl+C 退出。';
    });
    try {
      final result = await operation();
      if (!timer.isActive) notice.value = null;
      return result;
    } on Object {
      notice.value = failure;
      rethrow;
    } finally {
      timer.cancel();
    }
  }

  @override
  Future<String?> read(String key) => _perform(() => _keys.read(key: key));
  @override
  Future<void> write(String key, String value) =>
      _perform(() => _keys.write(key: key, value: value));
  @override
  Future<void> delete(String key) => _perform(() => _keys.delete(key: key));
  Future<void> _clear() => _perform(() => _keys.deleteAll());

  static Future<SimKeychain> prepareIos({required bool reset}) async {
    final keys = SimKeychain._(simulationId, null);
    if (reset) await keys._clear();
    return keys;
  }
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
