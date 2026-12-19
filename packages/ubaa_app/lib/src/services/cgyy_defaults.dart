import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart'
    show CgyyReservationDefaultsStore;
import '../session/authenticated_session.dart';

/// 在偏好迁移后，按预约表单打开时的账号读取和保存研讨室默认值。
final class CgyyDefaultPreferences {
  const CgyyDefaultPreferences(this._session, this._store, this._migration);

  final AuthenticatedSession _session;
  final CgyyReservationDefaultsStore _store;
  final Future<void> Function() _migration;

  Future<CgyyReservationDefaults?> read() async {
    await _migration();
    _session.checkCurrent();
    final value = await _store.read(_session.accountKey);
    _session.checkCurrent();
    return value;
  }

  Future<void> save(CgyyReservationDefaults value) async {
    await _migration();
    _session.checkCurrent();
    await _session.trackWrite(_store.write(_session.accountKey, value));
  }
}
