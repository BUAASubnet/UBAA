import 'package:ubaa_domain/ubaa_domain.dart';
import '../../write_callbacks.dart';

/// 宿主提供的研讨室读取、预约和取消能力。
final class CgyyDetailAccess {
  const CgyyDetailAccess({
    this.openLockDisplay,
    this.readLockDisplay,
    this.loadPurposes,
    this.loadDefaults,
    this.saveDefaults,
    this.hangzhou,
    this.prepareCancel,
    this.prepareSubmit,
  });

  final CgyyLockDisplayOpen? openLockDisplay;
  final CgyyLockDisplayRead? readLockDisplay;
  final Future<FeatureResult> Function(bool forceRefresh)? loadPurposes;
  final Future<CgyyReservationDefaults?> Function()? loadDefaults;
  final Future<void> Function(CgyyReservationDefaults)? saveDefaults;
  final HangzhouCgyyShellPreparers? hangzhou;
  final CgyyCancelPreparer? prepareCancel;
  final CgyyReservationPreparer? prepareSubmit;
}
