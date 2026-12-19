import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart' show YgdkReminderStore;
import '../session/authenticated_session.dart';

/// 在偏好迁移后，使用同一个账号作用域读取和保存阳光打卡提醒。
final class YgdkReminderPreferences {
  const YgdkReminderPreferences(this._session, this._store, this._migration);

  final AuthenticatedSession _session;
  final YgdkReminderStore _store;
  final Future<void> Function() _migration;

  Future<YgdkReminderSettings> read() async {
    await _migration();
    _session.checkCurrent();
    final value = await _store.read(_session.accountKey);
    _session.checkCurrent();
    return value;
  }

  Future<void> save(YgdkReminderSettings value) async {
    await _migration();
    _session.checkCurrent();
    // 保存同步入队，退出后的清理等待同一存储队列中的操作结束。
    await _session.trackWrite(_store.write(_session.accountKey, value));
    _session.checkCurrent();
  }
}
