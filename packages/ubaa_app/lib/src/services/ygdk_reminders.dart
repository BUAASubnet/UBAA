import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart' show YgdkReminderStore;
import '../bridge/bridge_exceptions.dart' show LocalDataOwnerScope;

/// 在偏好迁移后，使用同一个账号作用域读取和保存阳光打卡提醒。
final class YgdkReminderPreferences {
  const YgdkReminderPreferences(this._owner, this._store, this._migration);

  final LocalDataOwnerScope _owner;
  final YgdkReminderStore _store;
  final Future<void> Function() _migration;

  Future<YgdkReminderSettings> read() async {
    await _migration();
    _owner.checkCurrent();
    final value = await _store.read(_owner.accountKey);
    _owner.checkCurrent();
    return value;
  }

  Future<void> save(YgdkReminderSettings value) async {
    await _migration();
    _owner.checkCurrent();
    // 保存同步入队，退出后的清理等待同一存储队列中的操作结束。
    await _store.write(_owner.accountKey, value);
    _owner.checkCurrent();
  }
}
