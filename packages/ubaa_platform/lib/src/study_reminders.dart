import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'infrastructure/preferences.dart';

/// 账号偏好中只保存北京时间的分钟数、随机回流标识及上次前台提醒日期。
/// 系统通知使用同一个槽位。串行替换，防止切号时旧注册晚于新账号的取消。
final class StudyReminderStore implements StudyNotificationDevice {
  StudyReminderStore({
    required String scope,
    required PreferenceValues values,
    bool? system,
  }) : system = system ?? (Platform.isIOS || Platform.isMacOS),
       _prefs = AccountPreferences(
         scope: scope,
         kind: 'study_alarm',
         values: values,
         encode: (v) => {
           'minute': v.minute,
           'token': v.token,
           'shown': v.shown,
         },
         decode: (raw) {
           if (raw case {
             'minute': int minute,
             'token': String token,
             'shown': String? shown,
           } when minute >= 0 && minute < 1440 && token.isNotEmpty) {
             return (minute: minute, token: token, shown: shown);
           }
           throw const FormatException('提醒时间无效');
         },
       );
  static const _channel = MethodChannel('cn.edu.buaa.ubaa/study-reminders');
  @override
  final bool system;
  final AccountPreferences<StudyAlarm> _prefs;
  Future<void> _tail = Future.value();
  VoidCallback? _listener;

  Future<StudyAlarm?> read(String account) => _prefs.read(account);
  Future<void> clear(String account) => _prefs.clear(account);

  StudyReminderScope bind(String account, bool Function() current) => (
    owner: (this, account),
    current: current,
    device: this,
    read: () => read(account),
    save: (alarm) async {
      if (!current()) return;
      if (alarm == null) {
        await clear(account);
      } else {
        await _prefs.write(account, alarm);
      }
    },
  );

  @override
  StudyAlarm alarm(int minute, StudyAlarm? previous) {
    final random = Random.secure();
    return (
      minute: minute,
      token:
          previous?.token ??
          base64Url.encode(List.generate(16, (_) => random.nextInt(256))),
      shown: previous?.shown,
    );
  }

  @override
  void attach(VoidCallback listener) {
    _listener = listener;
    if (system) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'opened') _listener?.call();
      });
    }
  }

  @override
  void detach(VoidCallback listener) {
    if (_listener != listener) return;
    // 仅当前绑定能撤销通知，迟到的旧页面销毁不能取消新账号的排期。
    signOut().ignore();
  }

  @override
  Future<String?> takeOpen() async =>
      system ? await _channel.invokeMethod<String>('takeOpen') : null;
  @override
  Future<bool> authorize() async =>
      !system || await _channel.invokeMethod<bool>('authorize') == true;

  @override
  Future<void> enqueue(Future<void> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.catchError((Object _) {});
    return result;
  }

  @override
  Future<bool> replace(StudyAlarm? alarm) async {
    if (!system) return true;
    if (alarm == null) {
      await _channel.invokeMethod<void>('cancel');
      return true;
    }
    return await _channel.invokeMethod<bool>('schedule', {
          'minute': alarm.minute,
          'token': alarm.token,
        }) ==
        true;
  }

  Future<void> signOut() {
    _listener = null;
    if (system) _channel.setMethodCallHandler(null);
    return enqueue(() async {
      await replace(null);
      await takeOpen();
    });
  }
}
