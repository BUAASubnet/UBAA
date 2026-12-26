import 'dart:async';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../write_callbacks.dart' show CgyyReservationStarter;

/// 仅当前读取帧内存；不写入账号存储、日志或学校接口。
class CgyyFormDraft extends ChangeNotifier {
  // null 表示尚未编辑。空字符串表示用户已清空，不再回填。
  String? phone, theme, people, content, joiners;
  int? purpose;
  bool? philosophy, offSchool;
  int generation = 0;

  void clear() {
    phone = theme = people = content = joiners = null;
    purpose = null;
    philosophy = offSchool = null;
    generation++;
    notifyListeners();
  }
}

class CgyyFormContext {
  const CgyyFormContext({
    required this.draft,
    this.loadPurposes,
    this.generationSignal,
    this.loadDefaults,
    this.saveDefaults,
    this.route,
    this.submit,
  });
  final CgyyFormDraft draft;
  final ValueListenable<int>? generationSignal;
  final Future<ReadResult<CgyyPurposeTypes>> Function(bool forceRefresh)?
  loadPurposes;

  /// 只预填尚未编辑的字段，提交时使用输入框的当前内容。
  final Future<CgyyReservationDefaults?> Function()? loadDefaults;
  final Future<void> Function(CgyyReservationDefaults)? saveDefaults;
  final ConnectionMode? route;

  /// 设置后在表单页内等待提交并展示加载态，完成后再关闭表单。
  final CgyyReservationStarter? submit;

  CgyyFormContext withSubmit(CgyyReservationStarter? submit) => CgyyFormContext(
    draft: draft,
    generationSignal: generationSignal,
    loadPurposes: loadPurposes,
    loadDefaults: loadDefaults,
    saveDefaults: saveDefaults,
    route: route,
    submit: submit,
  );
}
