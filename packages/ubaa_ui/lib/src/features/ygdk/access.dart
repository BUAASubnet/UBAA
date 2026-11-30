import 'package:flutter/foundation.dart' show ValueChanged;
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../write_callbacks.dart';

/// 宿主提供的阳光打卡记录回读、提醒和提交能力。
final class YgdkDetailAccess {
  const YgdkDetailAccess({
    this.recordsReadback,
    this.loadReminder,
    this.saveReminder,
    this.publishReminder,
    this.prepareSubmit,
    this.pickPhoto,
    this.capturePhoto,
    this.refreshAfterWrite,
  });

  final FeatureSnapshot? recordsReadback;
  final Future<YgdkReminderSettings> Function()? loadReminder;
  final Future<void> Function(YgdkReminderSettings)? saveReminder;
  final ValueChanged<YgdkReminderSettings?>? publishReminder;
  final YgdkSubmitPreparer? prepareSubmit;
  final YgdkPhotoPicker? pickPhoto;
  final YgdkPhotoPicker? capturePhoto;
  final YgdkSubmissionRefresher? refreshAfterWrite;
}
