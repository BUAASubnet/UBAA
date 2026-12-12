import 'dart:async';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../write_callbacks.dart' show CgyyReservationStarter;

/// 仅当前读取帧内存；不写入账号存储、日志或学校接口。
class CgyyFormDraft extends ChangeNotifier {
  String phone = '', theme = '', people = '', content = '', joiners = '';
  int? purpose;
  bool philosophy = false, offSchool = false;
  int generation = 0;

  void clear() {
    phone = theme = content = joiners = '';
    people = '';
    purpose = null;
    philosophy = offSchool = false;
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
  final Future<FeatureResult> Function(bool forceRefresh)? loadPurposes;

  /// 上一次填写内容：未改动的输入框以灰字显示并按原值提交。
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
