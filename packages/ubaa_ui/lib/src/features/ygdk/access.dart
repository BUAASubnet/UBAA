import 'package:flutter/foundation.dart' show ValueChanged;
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../write_callbacks.dart';

/// 宿主提供的阳光打卡记录读取、提醒和提交能力。
final class YgdkDetailAccess {
  const YgdkDetailAccess({
    this.recordsReadback,
    this.loadReminder,
    this.saveReminder,
    this.publishReminder,
    this.submit,
    this.pickPhoto,
    this.capturePhoto,
  });

  final FeatureSnapshot? recordsReadback;
  final Future<YgdkReminderSettings> Function()? loadReminder;
  final Future<void> Function(YgdkReminderSettings)? saveReminder;
  final ValueChanged<YgdkReminderSettings?>? publishReminder;
  final YgdkSubmitExecutor? submit;
  final YgdkPhotoPicker? pickPhoto;
  final YgdkPhotoPicker? capturePhoto;
}
