import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

/// 公开数据的安全边界；常规签名由消费者编译与生成零漂移检查负责。
void main() {
  test('账号范围只公开学段和校区枚举', () {
    final source = File('lib/src/rust/api/campus.dart').readAsStringSync();
    final declaration = RegExp(
      r'class BridgeAccountScope \{(?<body>.*?)\n\}',
      dotAll: true,
    ).firstMatch(source);
    expect(declaration, isNotNull);
    final fields = RegExp(r'^\s*final\s+(.+);$', multiLine: true)
        .allMatches(declaration!.namedGroup('body')!)
        .map((field) => field.group(1));
    expect(fields, [
      'BridgeStudentKind? academic',
      'BridgeCampusArea? detectedCampus',
      'BridgeCampusPreference campusPreference',
      'BridgeCampusArea effectiveCampus',
    ]);
    expect(BridgeStudentKind.values.map((kind) => kind.name), [
      'undergraduate',
      'graduate',
    ]);
    expect(BridgeCampusArea.values.map((area) => area.name), [
      'beijing',
      'hangzhou',
    ]);
    expect(BridgeCampusPreference.values.map((preference) => preference.name), [
      'auto',
      'beijing',
      'hangzhou',
    ]);
  });

  test('冷启动快照与单向事件类型不暴露凭据或内部协议字段', () {
    final clientSource = File(
      'lib/src/rust/api/client.dart',
    ).readAsStringSync();
    for (final name in <String>[
      'BridgeBootstrapSnapshot',
      'BridgeEvent',
      'BridgeHomeTodoPreviewItem',
    ]) {
      final declaration = RegExp(
        'class $name \\{(?<body>.*?)\\n\\}',
        dotAll: true,
      ).firstMatch(clientSource);
      expect(declaration, isNotNull, reason: '缺少生成类型 $name');
      final body = declaration!.namedGroup('body')!;
      for (final forbidden in ['password', 'cookie', 'token', 'cacheKey']) {
        expect(body, isNot(contains(forbidden)));
      }
    }
    final write = File('lib/src/rust/api/write.dart').readAsStringSync();
    expect(write, contains('class BridgeActionResult'));
    expect(write, isNot(contains('BridgeWriteIntent')));
    expect(write, isNot(contains('BridgeWriteReadbackHint')));
  });

  test('缓存用量只公开数值且不包含原始路径字符串', () {
    final source = File('lib/src/rust/api/cache.dart').readAsStringSync();
    final body = RegExp(
      r'class BridgeCacheUsage \{(?<body>.*?)\n\}',
      dotAll: true,
    ).firstMatch(source)!.namedGroup('body')!;
    expect(body, isNot(contains('String')));
    for (final field in [
      'entryCount',
      'contentBytes',
      'databaseBytes',
      'reusableBytes',
      'softLimitBytes',
      'hardLimitBytes',
    ]) {
      expect(body, contains(field));
    }
    final client = File('lib/src/rust/api/client.dart').readAsStringSync();
    expect(client, contains('Future<BridgeCacheUsage> cacheUsage()'));
    expect(client, contains('Future<void> clearCache()'));
    expect(File('lib/src/rust/api/offline.dart').existsSync(), isFalse);
    expect(client, isNot(contains('class BridgeOfflineCache')));
  });

  test('离线资料沿用展示白名单，不公开证件号码和认证材料', () {
    final cached = File('lib/src/rust/api/read/cached.dart').readAsStringSync();
    expect(cached, contains('final BridgeUserProfile data;'));
    final source = File('lib/src/rust/api/client.dart').readAsStringSync();
    final body = RegExp(
      r'class BridgeUserProfile \{(?<body>.*?)\n\}',
      dotAll: true,
    ).firstMatch(source)!.namedGroup('body')!;
    for (final field in ['idCardNumber', 'password', 'cookie', 'token']) {
      expect(body, isNot(contains('final String? $field;')));
    }
  });

  test('阳光记录页使用独立时间且分类索引不冒充数据新鲜度', () {
    final source = File('lib/src/rust/api/read/cached.dart').readAsStringSync();
    final selector = RegExp(
      r'class BridgeCachedYgdkSelection \{(?<body>.*?)\n\}',
      dotAll: true,
    ).firstMatch(source)!;
    expect(selector.namedGroup('body'), isNot(contains('fetchedAt')));
    expect(source, contains('class BridgeCachedYgdkRecords'));
    expect(source, contains('classifyId'));
    for (final forbidden in [
      'submitTarget',
      'submitEligibility',
      'images',
      'token',
      'cookie',
    ]) {
      expect(source, isNot(contains(forbidden)));
    }
  });

  test('评教缓存类型仅展示课程而不公开提交材料', () {
    final source = File('lib/src/rust/api/read/cached.dart').readAsStringSync();
    final type = RegExp(
      r'class BridgeCachedEvaluationCourse \{(?<body>.*?)\n\}',
      dotAll: true,
    ).firstMatch(source);
    expect(type, isNotNull);
    for (final field in [
      'Eligibility',
      'Target',
      'rwid',
      'wjid',
      'msid',
      'pjrdm',
      'pjrmc',
    ]) {
      expect(type!.namedGroup('body'), isNot(contains(field)));
    }
  });

  test('图书馆缓存公开类型不含预约取消资格', () {
    final source = File(
      'lib/src/rust/api/read/cached_services.dart',
    ).readAsStringSync();
    for (final name in [
      'BridgeCachedLibBookSeat',
      'BridgeCachedLibBookBooking',
    ]) {
      final type = RegExp(
        'class $name \\{(?<body>.*?)\\n\\}',
        dotAll: true,
      ).firstMatch(source);
      expect(type, isNotNull);
      for (final field in ['Eligibility', 'Target', 'token', 'cookie']) {
        expect(type!.namedGroup('body'), isNot(contains(field)));
      }
    }
  });

  test('研讨室缓存 DTO 不跨公开边界传递资格和内部材料', () {
    final source = File(
      'lib/src/rust/api/read/cached_services.dart',
    ).readAsStringSync();
    for (final name in [
      'BridgeCachedCgyyOrder',
      'BridgeCachedCgyySlotStatus',
    ]) {
      final type = RegExp(
        'class $name \\{(?<body>.*?)\\n\\}',
        dotAll: true,
      ).firstMatch(source);
      expect(type, isNotNull);
      final body = type!.namedGroup('body')!;
      for (final field in [
        'Eligibility',
        'Target',
        'tradeNo',
        'phone',
        'joiners',
        'checkContent',
        'handleReason',
        'remark',
        'takeUp',
      ]) {
        expect(body, isNot(contains(field)), reason: '$name 禁止透传 $field');
      }
    }
  });

  test('博雅持久只读 DTO 同样遵守内部材料禁曝边界', () {
    final cached = File(
      'lib/src/rust/api/read/cached_services.dart',
    ).readAsStringSync();
    final matched = RegExp(
      r'class BridgeCachedBykcChosenCourse \{(?<body>.*?)\n\}',
      dotAll: true,
    ).firstMatch(cached);
    expect(matched, isNotNull);
    final body = matched!.namedGroup('body')!;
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

  final client = File('lib/src/rust/api/client.dart').readAsStringSync();
  final read = File('lib/src/rust/api/read.dart').readAsStringSync();

  test('评教不恢复已移除的局部读取入口', () {
    expect(client, isNot(contains('evaluationPending')));
    expect(client, isNot(contains('evaluation_pending')));
  });

  test('场馆取消回读固定 caller-pinned 路线且不伪装 Auto 决策', () {
    for (final name in <String>[
      'BridgeCallerPinnedCgyyOrder',
      'BridgeCallerPinnedCgyyOrders',
    ]) {
      final declaration = RegExp(
        'class $name \\{(?<body>.*?)\\n\\}',
        dotAll: true,
      ).firstMatch(read);
      expect(declaration, isNotNull, reason: '生成 DTO 缺少 $name');
      final body = declaration!.namedGroup('body')!;
      expect(body, contains('final BridgeConnectionMode pinnedRoute;'));
      expect(body, isNot(contains('BridgeRouteDecision')));
    }
  });

  test('生成 DTO 快照固定全部公开读取枚举', () {
    const enums = <String, List<String>>{
      'BridgeActionEligibility': <String>['allowed', 'denied', 'unknown'],
      'BridgeBykcCourseCategory': <String>['boya', 'unknown'],
      'BridgeBykcCourseStatus': <String>[
        'expired',
        'selected',
        'preview',
        'ended',
        'full',
        'available',
      ],
      'BridgeBykcCourseSubCategory': <String>[
        'moral',
        'aesthetic',
        'labor',
        'safetyHealth',
        'other',
        'unknown',
      ],
      'BridgeCgyyPurposeSource': <String>['upstream', 'staticFallback'],
      'BridgeJudgeSubmissionStatus': <String>[
        'submitted',
        'partial',
        'unsubmitted',
        'unknown',
      ],
      'BridgeSpocSubmissionStatus': <String>[
        'submitted',
        'unsubmitted',
        'unknown',
      ],
    };
    final enumNames = RegExp(
      r'^enum (Bridge[A-Za-z0-9]+)\b',
      multiLine: true,
    ).allMatches(read).map((match) => match.group(1)!).toSet();

    expect(enumNames, enums.keys.toSet());
    for (final entry in enums.entries) {
      final declaration = RegExp(
        'enum ${RegExp.escape(entry.key)}\\s*\\{(?<body>[^}]*)\\}',
        dotAll: true,
      ).firstMatch(read);
      expect(declaration, isNotNull, reason: '生成 DTO 缺少 ${entry.key}');
      final values = declaration!
          .namedGroup('body')!
          .split(',')
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .toList();
      expect(values, entry.value, reason: '${entry.key} 成员发生漂移');
    }
  });

  test('场馆订单 DTO 不跨 FFI 暴露敏感订单字段', () {
    final match = RegExp(
      r'class BridgeCgyyOrder \{(?<body>.*?)\n\}',
      dotAll: true,
    ).firstMatch(read);
    expect(match, isNotNull);
    final body = match!.namedGroup('body')!;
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
  });

  test('场馆时段与博雅已选课程 DTO 不暴露内部材料', () {
    final chosen = RegExp(
      r'class BridgeBykcChosenCourse \{(?<body>.*?)\n\}',
      dotAll: true,
    ).firstMatch(read);
    expect(chosen, isNotNull);
    final chosenBody = chosen!.namedGroup('body')!;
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

    final slot = RegExp(
      r'class BridgeCgyySlotStatus \{(?<body>.*?)\n\}',
      dotAll: true,
    ).firstMatch(read);
    expect(slot, isNotNull);
    final slotBody = slot!.namedGroup('body')!;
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
    final record = RegExp(
      r'class BridgeYgdkRecord \{(?<body>.*?)\n\}',
      dotAll: true,
    ).firstMatch(read);
    expect(record, isNotNull);
    final body = record!.namedGroup('body')!;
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
