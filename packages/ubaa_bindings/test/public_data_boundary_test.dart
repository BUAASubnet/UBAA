import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

List<String> _fields(String source, String type) {
  final declaration = RegExp(
    'class $type \\{(?<body>.*?)\\n\\}',
    dotAll: true,
  ).firstMatch(source);
  expect(declaration, isNotNull, reason: '缺少生成类型 $type');
  return RegExp(r'^\s*final\s+(.+);$', multiLine: true)
      .allMatches(declaration!.namedGroup('body')!)
      .map((field) => field.group(1)!)
      .toList();
}

/// 公开数据的安全边界。常规签名由消费者编译与生成零漂移检查负责。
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
    final agendaSource = File(
      'lib/src/rust/api/agenda/school.dart',
    ).readAsStringSync();
    expect(clientSource, isNot(contains('class BridgeHomeTodoPreviewItem')));
    for (final (name, source) in <(String, String)>[
      ('BridgeBootstrapSnapshot', clientSource),
      ('BridgeEvent', clientSource),
      ('BridgeAgendaEntry', agendaSource),
    ]) {
      final declaration = RegExp(
        'class $name \\{(?<body>.*?)\\n\\}',
        dotAll: true,
      ).firstMatch(source);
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

  final client = File('lib/src/rust/api/client.dart').readAsStringSync();
  final read = File('lib/src/rust/api/read.dart').readAsStringSync();
  final cached = File('lib/src/rust/api/read/cached.dart').readAsStringSync();
  final cachedServices = File(
    'lib/src/rust/api/read/cached_services.dart',
  ).readAsStringSync();

  test('阳光记录页独立读取，分类索引与记录只公开约定字段', () {
    expect(
      client,
      matches(
        r'Future<BridgeRoutedYgdkRecords> ygdkRecords\(\{[^}]*int\? classifyId,',
      ),
    );
    expect(_fields(read, 'BridgeRoutedYgdkRecords'), [
      'BridgeYgdkRecordsPage data',
      'BridgeRouteDecision route',
    ]);
    expect(_fields(read, 'BridgeCallerPinnedYgdkRecords'), [
      'BridgeYgdkRecordsPage data',
      'BridgeConnectionMode pinnedRoute',
    ]);
    expect(_fields(read, 'BridgeYgdkOverview'), [
      'bool complete',
      'bool retainedCounts',
      'BridgeYgdkTermSummary summary',
      'int classifyId',
      'String classifyName',
      'int defaultItemId',
      'String defaultItemName',
      'List<BridgeYgdkItem> items',
    ]);
    expect(_fields(read, 'BridgeYgdkRecordsPage'), [
      'List<BridgeYgdkRecord> content',
      'int total',
      'int page',
      'int size',
      'bool hasMore',
    ]);
    expect(_fields(read, 'BridgeYgdkRecord'), [
      'int recordId',
      'int? itemId',
      'String? itemName',
      'String? startTime',
      'String? endTime',
      'String? place',
      'int imageCount',
      'bool isOpen',
      'int? state',
      'String? createdAt',
      'String? createdAtLabel',
    ]);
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

  test('图书馆公开类型只含展示字段和在线预约取消所需资格', () {
    expect(client, contains('Future<BridgeRoutedLibBookSeats> libbookSeats('));
    expect(
      client,
      contains('Future<BridgeRoutedLibBookBookings> libbookBookings('),
    );
    expect(_fields(read, 'BridgeRoutedLibBookSeats'), [
      'List<BridgeLibBookSeat> data',
      'BridgeRouteDecision route',
    ]);
    expect(_fields(read, 'BridgeRoutedLibBookBookings'), [
      'BridgeLibBookBookingsPage data',
      'BridgeRouteDecision route',
    ]);
    expect(_fields(read, 'BridgeLibBookBookingsPage'), [
      'bool complete',
      'List<BridgeLibBookBooking> bookings',
      'int page',
      'int limit',
      'int total',
    ]);
    expect(_fields(read, 'BridgeLibBookSeat'), [
      'String id',
      'String name',
      'String no',
      'int? status',
      'String statusName',
      'BridgeActionEligibility reserveEligibility',
      'String? reserveTarget',
    ]);
    expect(_fields(read, 'BridgeLibBookBooking'), [
      'String id',
      'String nameMerge',
      'String areaName',
      'String seatNo',
      'String day',
      'String beginTime',
      'String endTime',
      'int? status',
      'String statusName',
      'BridgeActionEligibility cancelEligibility',
      'String? cancelTarget',
    ]);
  });

  test('研讨室缓存 DTO 不跨公开边界传递资格和内部材料', () {
    expect(
      client,
      contains('Future<BridgeCachedCgyyDetailRecord?> readCgyyDetailCached('),
    );
    expect(
      client,
      contains('Future<BridgeCachedCgyyOrdersRecord?> readCgyyOrdersCached('),
    );
    const metadata = [
      'BridgeConnectionMode sourceRoute',
      'PlatformInt64 fetchedAt',
      'bool complete',
    ];
    expect(_fields(cachedServices, 'BridgeCachedCgyyDetailRecord'), [
      'BridgeCachedCgyyOrder data',
      ...metadata,
    ]);
    expect(_fields(cachedServices, 'BridgeCachedCgyyOrdersRecord'), [
      'BridgeCachedCgyyOrdersPage data',
      ...metadata,
    ]);
    expect(_fields(cachedServices, 'BridgeCachedCgyyOrdersPage'), [
      'List<BridgeCachedCgyyOrder> content',
      'int totalElements',
      'int totalPages',
      'int size',
      'int number',
    ]);
    const orderFields = [
      'int? venueSiteId',
      'String? reservationDate',
      'String? reservationDateDetail',
      'String? venueSpaceName',
      'String? campusName',
      'String? venueName',
      'String? siteName',
      'String? reservationStartDate',
      'String? reservationEndDate',
      'int? orderStatus',
      'int? checkStatus',
      'String? theme',
      'String? purposeTypeName',
      'int? joinerNum',
    ];
    expect(_fields(cachedServices, 'BridgeCachedCgyyOrder'), [
      'BridgeCgyyOrderState state',
      'int id',
      ...orderFields,
    ]);
    expect(_fields(read, 'BridgeCgyyOrder'), [
      'int id',
      'BridgeCgyyOrderState state',
      ...orderFields,
      'BridgeActionEligibility cancelEligibility',
      'BridgeCgyyCancelOrderTarget? cancelTarget',
      'BridgeCgyyCancelOrderTarget? cancelledTarget',
    ]);
    expect(_fields(read, 'BridgeCgyySlotStatus'), [
      'int timeId',
      'int? reservationStatus',
      'BridgeActionEligibility reservationEligibility',
      'BridgeCgyyReservationTarget? reservationTarget',
      'String? startDate',
      'String? endDate',
      'String? adminRemark',
      'int? freeNum',
    ]);
    expect(_fields(read, 'BridgeCgyyCancelOrderTarget'), ['int orderId']);
    expect(_fields(read, 'BridgeCgyyReservationTarget'), [
      'int venueSiteId',
      'String reservationDate',
      'int spaceId',
      'int timeId',
      'int? venueSpaceGroupId',
      'int timeOrdinal',
    ]);
  });

  test('已移除的六个内存缓存入口及其 DTO 不再公开', () {
    final sources = '$client\n$read\n$cached\n$cachedServices';
    for (final name in [
      'readYgdkRecordsSelectionCached',
      'readYgdkRecordsCached',
      'readLibbookSeatsCached',
      'readLibbookBookingsCached',
      'readCgyyDayCached',
      'readBykcCoursesCached',
      'BridgeCachedYgdkSelection',
      'BridgeCachedYgdkRecords',
      'BridgeYgdkRecordsSelection',
      'BridgeCachedLibBookSeat',
      'BridgeCachedLibBookBooking',
      'BridgeCachedLibBookBookingsPage',
      'BridgeCachedLibBookBookingsRecord',
      'BridgeCachedCgyyDayInfo',
      'BridgeCachedCgyySlotStatus',
      'BridgeCachedCgyySpaceAvailability',
      'BridgeCachedBykcCourse',
      'BridgeCachedBykcCoursePage',
      'BridgeCachedBykcSupplement',
    ]) {
      expect(sources, isNot(matches(RegExp('\\b$name\\b'))));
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
      'BridgeCgyyOrderState': <String>[
        'established',
        'pending',
        'rejected',
        'cancelled',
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
