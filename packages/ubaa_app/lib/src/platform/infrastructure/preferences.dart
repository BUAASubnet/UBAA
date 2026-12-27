import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

/// 仅普通 UI 偏好；密码、会话与业务内容不进入此端口。
abstract interface class PreferenceValues {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> remove(String key);
}

/// 合成宿主使用的普通偏好端口。
final class MemoryPreferenceValues implements PreferenceValues {
  final _values = <String, String>{};
  final _accountPreferencesTails = <String, Future<void>>{};
  @override
  Future<String?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    _values.remove(key);
  }
}

/// 按账号隔离的本机数据存储，退出并清除本机数据时按账号键统一清理。
abstract interface class AccountScopedStore {
  Future<void> clearAccount(String account);
}

/// 将旧学号键中的普通偏好移到本机账号的稳定键。
abstract interface class AccountPreferenceMigration {
  Future<bool> migrateAccount(String previous, String current);
}

final class PluginPreferenceValues implements PreferenceValues {
  PluginPreferenceValues({bool? isOhos})
    : _isOhos = isOhos ?? Platform.operatingSystem == 'ohos';
  final bool _isOhos;
  SharedPreferencesAsync? _async;
  SharedPreferencesAsync get _store => _async ??= SharedPreferencesAsync();
  // OHOS 社区插件实现标准 StorePlatform；直接调用避免旧门面的单例缓存。
  @override
  Future<String?> read(String key) async {
    if (!_isOhos) return _store.getString(key);
    final values = await SharedPreferencesStorePlatform.instance
        .getAllWithParameters(
          GetAllParameters(
            filter: PreferencesFilter(prefix: '', allowList: {key}),
          ),
        );
    return values[key] as String?;
  }

  @override
  Future<void> write(String key, String value) async {
    if (!_isOhos) return _store.setString(key, value);
    if (!await SharedPreferencesStorePlatform.instance.setValue(
      'String',
      key,
      value,
    )) {
      throw StateError('偏好保存失败');
    }
  }

  @override
  Future<void> remove(String key) async {
    if (!_isOhos) return _store.remove(key);
    if (!await SharedPreferencesStorePlatform.instance.remove(key)) {
      throw StateError('偏好清除失败');
    }
  }
}

/// 账号独立键，不进行整表读改写。文件后端的实例共享顺序，合成内存
/// 后端只与使用同一份内存的实例共享顺序。
final class AccountPreferences<T> {
  AccountPreferences({
    required this.scope,
    required this.kind,
    required this.decode,
    required this.encode,
    PreferenceValues? values,
  }) : values = values ?? PluginPreferenceValues();
  final String scope, kind;
  final T Function(Object?) decode;
  final Object Function(T) encode;
  final PreferenceValues values;
  static final Map<String, Future<void>> _tails = {};
  String _key(String account) {
    if (account.trim().isEmpty) throw ArgumentError('偏好账号不能为空');
    final digest = sha256.convert(utf8.encode(jsonEncode([scope, account])));
    return 'flutter.ubaa.preferences.v2.$kind.$digest';
  }

  Map<String, Future<void>> _tailsForStorage() {
    final storage = values;
    return storage is MemoryPreferenceValues
        ? storage._accountPreferencesTails
        : _tails;
  }

  Future<R> _serial<R>(String account, Future<R> Function(String) action) {
    final String key;
    try {
      key = _key(account);
    } catch (error, stackTrace) {
      return Future<R>.error(error, stackTrace);
    }
    final tails = _tailsForStorage();
    final tail = tails[key] ?? Future<void>.value();
    final next = tail.then((_) => action(key));
    late final Future<void> completion;
    completion = next
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() {
          if (identical(tails[key], completion)) {
            tails.remove(key);
          }
        });
    tails[key] = completion;
    return next;
  }

  Future<T?> _read(String key) async {
    final raw = await values.read(key);
    return raw == null ? null : decode(jsonDecode(raw));
  }

  Future<T?> read(String account) => _serial(account, _read);
  Future<bool> migrateAccount(
    String previous,
    String current, {
    T? Function(T old, T current)? merge,
  }) async {
    if (previous == current) return false;
    final oldKey = _key(previous);
    final key = _key(current);
    final tails = _tailsForStorage();
    final prevOld = tails[oldKey] ?? Future<void>.value();
    final prevCurrent = tails[key] ?? Future<void>.value();
    final done = Completer<void>();
    late final Future<void> completion;
    completion = done.future.whenComplete(() {
      if (identical(tails[oldKey], completion)) tails.remove(oldKey);
      if (identical(tails[key], completion)) tails.remove(key);
    });
    tails[oldKey] = completion;
    tails[key] = completion;
    try {
      await Future.wait<void>([prevOld, prevCurrent]);
      final old = await _read(oldKey);
      if (old == null) return false;
      final existing = await _read(key);
      final value = existing == null ? old : merge?.call(old, existing);
      if (value != null) await values.write(key, jsonEncode(encode(value)));
      await values.remove(oldKey);
      return value != null;
    } finally {
      done.complete();
    }
  }

  Future<void> write(String account, T value) => update(account, (_) => value);

  /// 整值覆盖单个账号键（用于独立拆分的单值偏好，损坏旧值时允许直接覆写恢复）。
  Future<void> replace(String account, T value) =>
      _serial(account, (key) => values.write(key, jsonEncode(encode(value))));

  Future<void> update(String account, T Function(T? current) transform) =>
      _serial(account, (key) async {
        // 损坏偏好不被普通保存静默覆盖。
        final value = transform(await _read(key));
        await values.write(key, jsonEncode(encode(value)));
      });

  Future<void> clear(String account) => _serial(account, (key) async {
    // 明确删除只依赖账号键；损坏的普通偏好也必须能够恢复。
    // 保留普通保存的严格解码，插件删除错误仍交由调用方处理。
    await values.remove(key);
  });
}
