import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _classBody(String source, String type) {
  final declaration = RegExp(
    'class $type \\{(?<body>.*?)\\n\\}',
    dotAll: true,
  ).firstMatch(source);
  expect(declaration, isNotNull, reason: '缺少生成类型 $type');
  return declaration!.namedGroup('body')!;
}

/// 公开数据的安全边界。常规签名由消费者编译与生成零漂移检查负责。
void main() {
  final client = File('lib/src/rust/api/client.dart').readAsStringSync();
  final read = File('lib/src/rust/api/read.dart').readAsStringSync();
  final cached = File('lib/src/rust/api/read/cached.dart').readAsStringSync();
  final cachedServices = File(
    'lib/src/rust/api/read/cached_services.dart',
  ).readAsStringSync();

  test('冷启动快照与单向事件类型不暴露凭据或内部协议字段', () {
    final agendaSource = File(
      'lib/src/rust/api/agenda/school.dart',
    ).readAsStringSync();
    for (final (name, source) in <(String, String)>[
      ('BridgeBootstrapSnapshot', client),
      ('BridgeEvent', client),
      ('BridgeAgendaEntry', agendaSource),
    ]) {
      final body = _classBody(source, name);
      for (final forbidden in ['password', 'cookie', 'token', 'cacheKey']) {
        expect(body, isNot(contains(forbidden)));
      }
    }
  });

  test('缓存用量只公开数值且不包含原始路径字符串', () {
    final source = File('lib/src/rust/api/cache.dart').readAsStringSync();
    final body = _classBody(source, 'BridgeCacheUsage');
    expect(body, isNot(contains('String')));
  });

  test('离线资料沿用展示白名单，不公开证件号码和认证材料', () {
    expect(cached, contains('final BridgeUserProfile data;'));
    final body = _classBody(client, 'BridgeUserProfile');
    for (final field in ['idCardNumber', 'password', 'cookie', 'token']) {
      expect(body, isNot(contains('final String? $field;')));
    }
  });

  test('评教缓存类型仅展示课程而不公开提交材料', () {
    final body = _classBody(cached, 'BridgeCachedEvaluationCourse');
    for (final field in [
      'Eligibility',
      'Target',
      'rwid',
      'wjid',
      'msid',
      'pjrdm',
      'pjrmc',
    ]) {
      expect(body, isNot(contains(field)));
    }
  });

  test('博雅持久只读 DTO 同样遵守内部材料禁曝边界', () {
    final body = _classBody(cachedServices, 'BridgeCachedBykcChosenCourse');
    expect(body, contains('final int? checkin;'));
    for (final field in [
      'homework',
      'homeworkAttachmentName',
      'homeworkAttachmentPath',
      'signInfo',
      'Eligibility',
      'signPoints',
    ]) {
      expect(
        body,
        isNot(contains(field)),
        reason: '缓存 Bridge DTO 不得绕过既有禁曝边界：$field',
      );
    }
  });

  test('场馆订单 DTO 不跨 FFI 暴露敏感订单字段', () {
    final body = _classBody(read, 'BridgeCgyyOrder');
    for (final forbidden in <String>[
      'tradeNo',
      'phone',
      'payStatus',
      'activityContent',
      'joiners',
      'checkContent',
      'handleReason',
      'remark',
    ]) {
      expect(
        body,
        isNot(contains(forbidden)),
        reason: 'BridgeCgyyOrder 不得暴露 $forbidden',
      );
    }

    final cachedBody = _classBody(cachedServices, 'BridgeCachedCgyyOrder');
    for (final forbidden in <String>[
      'Eligibility',
      'Target',
      'tradeNo',
      'phone',
    ]) {
      expect(
        cachedBody,
        isNot(contains(forbidden)),
        reason: 'BridgeCachedCgyyOrder 不得暴露写入资格或敏感字段：$forbidden',
      );
    }
  });

  test('场馆时段与博雅已选课程 DTO 不暴露内部材料', () {
    final chosenBody = _classBody(read, 'BridgeBykcChosenCourse');
    expect(
      chosenBody,
      contains('final int? checkin;'),
      reason: '缺失考勤状态必须跨 Bridge 保留为 null',
    );
    for (final forbidden in <String>[
      'homework',
      'homeworkAttachmentName',
      'homeworkAttachmentPath',
      'signInfo',
      'final bool canSign',
      'final bool canSignOut',
    ]) {
      expect(
        chosenBody,
        isNot(contains(forbidden)),
        reason: 'BridgeBykcChosenCourse 不得暴露 $forbidden',
      );
    }

    final slotBody = _classBody(read, 'BridgeCgyySlotStatus');
    expect(slotBody, contains('final int? reservationStatus;'));
    expect(
      slotBody,
      contains('final BridgeActionEligibility reservationEligibility;'),
    );
    expect(
      slotBody,
      contains('final BridgeCgyyReservationTarget? reservationTarget;'),
    );
    expect(slotBody, isNot(contains('isReservable')));
    for (final forbidden in <String>[
      'tradeNo',
      'orderId',
      'useNum',
      'alreadyNum',
      'takeUp',
      'takeUpExplain',
    ]) {
      expect(
        slotBody,
        isNot(contains(forbidden)),
        reason: 'BridgeCgyySlotStatus 不得暴露 $forbidden',
      );
    }
  });

  test('阳光打卡记录 DTO 不暴露图片地址', () {
    final body = _classBody(read, 'BridgeYgdkRecord');
    expect(
      body,
      isNot(contains('images')),
      reason: 'BridgeYgdkRecord 不得暴露图片地址列表',
    );
    expect(body, contains('imageCount'));
  });

  test('写入收据不透传完整订单', () {
    final write = File('lib/src/rust/api/write.dart').readAsStringSync();
    expect(write, isNot(contains('final BridgeCgyyOrder? order;')));
  });
}
