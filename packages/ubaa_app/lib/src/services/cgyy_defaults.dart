import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart'
    show CgyyReservationDefaultsStore;
import '../bridge/bridge_exceptions.dart' show LocalDataOwnerScope;

/// 在偏好迁移后，按预约表单打开时的账号读取和保存研讨室默认值。
final class CgyyDefaultPreferences {
  const CgyyDefaultPreferences(this._owner, this._store, this._migration);

  final LocalDataOwnerScope _owner;
  final CgyyReservationDefaultsStore _store;
  final Future<void> Function() _migration;

  Future<CgyyReservationDefaults?> read() async {
    await _migration();
    _owner.checkCurrent();
    final value = await _store.read(_owner.accountKey);
    _owner.checkCurrent();
    return value;
  }

  Future<void> save(CgyyReservationDefaults value) async {
    await _migration();
    _owner.checkCurrent();
    await _store.write(_owner.accountKey, value);
  }
}
