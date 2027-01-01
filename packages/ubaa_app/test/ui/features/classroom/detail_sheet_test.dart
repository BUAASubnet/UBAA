import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/bridge/bridge_exceptions.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/classroom/content.dart';
import 'package:ubaa_app/src/ui/features/classroom/detail_sheet.dart';
import 'package:ubaa_app/src/ui/features/classroom/page.dart';
import 'package:ubaa_app/src/ui/theme.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

const _sampleRoom = ClassroomInfo(
  id: 'room-102',
  floorId: 'floor-main',
  name: '主102',
  availableSections: '5,6,7,8',
);

BridgeClassroomQuery _sampleQuery() => const BridgeClassroomQuery(
  code: 0,
  message: '',
  floors: [
    BridgeClassroomFloor(name: '主楼', rooms: [_sampleRoom]),
  ],
);

ClassroomDetail _sampleDetail({
  String weekLabel = '12.28-01.03 第17周',
  String anchorDate = '2026-12-28',
  List<String> weekdays = const [
    '2026-12-28',
    '2026-12-29',
    '2026-12-30',
    '2026-12-31',
    '2027-01-01',
    '2027-01-02',
    '2027-01-03',
  ],
  List<ClassroomCourseSession> sessions = const [
    ClassroomCourseSession(
      weekday: 1,
      startSection: 1,
      sectionCount: 2,
      name: '高等数学（一）',
    ),
    ClassroomCourseSession(
      weekday: 4,
      startSection: 3,
      sectionCount: 2,
      name: '学院学术研讨会借用活动名称非常长用于验证完整展示',
    ),
  ],
}) => ClassroomDetail(
  code: 0,
  message: '',
  campusName: '学院路校区',
  buildingName: '主楼',
  roomName: '主102',
  capacity: 80,
  weekLabel: weekLabel,
  anchorDate: anchorDate,
  weekdays: weekdays,
  sessions: sessions,
);

Widget _wrap(Widget child, {Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: brightness == Brightness.dark
          ? UbaaTheme.dark()
          : UbaaTheme.light(),
      home: Scaffold(body: child),
    );

void main() {
  test('uiClassroomWeekMonday 将同周日期归一到周一', () {
    expect(
      uiClassroomWeekMonday(DateTime(2026, 12, 31)),
      DateTime(2026, 12, 28),
    );
    expect(uiClassroomWeekMonday(DateTime(2027, 1, 3)), DateTime(2026, 12, 28));
    expect(
      uiClassroomWeekMonday(DateTime(2026, 12, 28)),
      DateTime(2026, 12, 28),
    );
  });

  testWidgets('点击教室名或时间轴打开详情面板并展示容量、周标签与课程', (tester) async {
    final requested = <ClassroomDetailKey>[];
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is ClassroomsKey) {
          return ReadResult<BridgeClassroomQuery>(
            data: _sampleQuery(),
            resolvedRoute: ConnectionMode.direct,
          );
        }
        if (key is ClassroomDetailKey) {
          requested.add(key);
          return ReadResult<ClassroomDetail>(
            data: _sampleDetail(),
            resolvedRoute: ConnectionMode.direct,
          );
        }
        return null;
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);

    await withClock(Clock.fixed(DateTime.utc(2026, 12, 31, 1)), () async {
      await tester.pumpWidget(
        _wrap(
          ClassroomPage(
            store: store,
            initialCampus: 1,
            initialDate: DateTime(2026, 12, 31),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 点击时间轴区域打开周课表详情。
      await tester.tap(find.byKey(const ValueKey('classroom-row-tap-0')));
      await tester.pumpAndSettle();

      expect(requested.single.campus, 1);
      expect(requested.single.floorId, 'floor-main');
      expect(requested.single.roomId, 'room-102');
      expect(requested.single.date, '2026-12-28');
      expect(find.text('学院路校区 · 主楼 · 容量 80人'), findsOneWidget);
      expect(find.text('12.28-01.03 第17周'), findsOneWidget);
      expect(find.text('高等数学（一）'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('classroom-detail-reset-week')),
        findsNothing,
      );

      // 关闭后点击教室名也能再次打开并复用同一周一槽位。
      await tester.tap(find.byKey(const ValueKey('classroom-detail-close')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('主102'));
      await tester.pumpAndSettle();
      expect(requested, hasLength(1));
      expect(find.text('高等数学（一）'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('支持前后周切换（±7天）、回到查询周与空周态', (tester) async {
    final requestedDates = <String>[];
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is ClassroomDetailKey) {
          requestedDates.add(key.date);
          if (key.date == '2026-12-21') {
            return ReadResult<ClassroomDetail>(
              data: _sampleDetail(
                weekLabel: '12.21-12.27 第16周',
                anchorDate: '2026-12-21',
                weekdays: const [
                  '2026-12-21',
                  '2026-12-22',
                  '2026-12-23',
                  '2026-12-24',
                  '2026-12-25',
                  '2026-12-26',
                  '2026-12-27',
                ],
                sessions: const [],
              ),
              resolvedRoute: ConnectionMode.direct,
            );
          }
          return ReadResult<ClassroomDetail>(
            data: _sampleDetail(
              weekLabel: key.date == '2027-01-04'
                  ? '01.04-01.10 第18周'
                  : '12.28-01.03 第17周',
              anchorDate: key.date,
              weekdays: key.date == '2027-01-04'
                  ? const [
                      '2027-01-04',
                      '2027-01-05',
                      '2027-01-06',
                      '2027-01-07',
                      '2027-01-08',
                      '2027-01-09',
                      '2027-01-10',
                    ]
                  : const [
                      '2026-12-28',
                      '2026-12-29',
                      '2026-12-30',
                      '2026-12-31',
                      '2027-01-01',
                      '2027-01-02',
                      '2027-01-03',
                    ],
            ),
            resolvedRoute: ConnectionMode.direct,
          );
        }
        return null;
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);

    await withClock(Clock.fixed(DateTime.utc(2026, 12, 31, 1)), () async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showClassroomDetailSheet(
                context,
                store: store,
                campus: 1,
                floorName: '主楼',
                room: _sampleRoom,
                initialDate: DateTime(2026, 12, 31),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      // 上一周：空周态仍可继续切换。
      await tester.tap(
        find.byKey(const ValueKey('classroom-detail-prev-week')),
      );
      await tester.pumpAndSettle();
      expect(find.text('12.21-12.27 第16周'), findsOneWidget);
      expect(find.text('本周暂无排课或借用记录'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('classroom-detail-reset-week')),
        findsOneWidget,
      );

      // 回到查询周。
      await tester.tap(
        find.byKey(const ValueKey('classroom-detail-reset-week')),
      );
      await tester.pumpAndSettle();
      expect(find.text('12.28-01.03 第17周'), findsOneWidget);
      expect(find.text('高等数学（一）'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('classroom-detail-reset-week')),
        findsNothing,
      );

      // 下一周。
      await tester.tap(
        find.byKey(const ValueKey('classroom-detail-next-week')),
      );
      await tester.pumpAndSettle();
      expect(find.text('01.04-01.10 第18周'), findsOneWidget);
      expect(find.text('1月'), findsOneWidget);
      expect(requestedDates, ['2026-12-28', '2026-12-21', '2027-01-04']);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('已有数据时刷新失败提示过期课表并支持重试', (tester) async {
    var shouldFail = false;
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is ClassroomDetailKey) {
          if (shouldFail) {
            throw const BackendException(UbaaErrorCode.networkError);
          }
          return ReadResult<ClassroomDetail>(
            data: _sampleDetail(),
            resolvedRoute: ConnectionMode.direct,
          );
        }
        return null;
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);

    await withClock(Clock.fixed(DateTime.utc(2026, 12, 31, 1)), () async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showClassroomDetailSheet(
                context,
                store: store,
                campus: 1,
                floorName: '主楼',
                room: _sampleRoom,
                initialDate: DateTime(2026, 12, 31),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.text('高等数学（一）'), findsOneWidget);

      shouldFail = true;
      await tester.tap(find.byKey(const ValueKey('classroom-detail-refresh')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('classroom-detail-stale-error')),
        findsOneWidget,
      );
      expect(find.text('高等数学（一）'), findsOneWidget);

      shouldFail = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('classroom-detail-stale-error')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('低高度横屏空周面板不发生溢出', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 360);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async => key is ClassroomDetailKey
          ? ReadResult<ClassroomDetail>(
              data: _sampleDetail(sessions: const []),
              resolvedRoute: ConnectionMode.direct,
            )
          : null;
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);

    await withClock(Clock.fixed(DateTime.utc(2026, 12, 31, 1)), () async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showClassroomDetailSheet(
                context,
                store: store,
                campus: 1,
                floorName: '主楼',
                room: _sampleRoom,
                initialDate: DateTime(2026, 12, 31),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.text('本周暂无排课或借用记录'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('加载失败展示错误卡片并支持重试恢复', (tester) async {
    var fail = true;
    final gate = Completer<void>();
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is ClassroomDetailKey) {
          if (fail) {
            await gate.future;
            throw const BackendException(UbaaErrorCode.networkError);
          }
          return ReadResult<ClassroomDetail>(
            data: _sampleDetail(),
            resolvedRoute: ConnectionMode.direct,
          );
        }
        return null;
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);

    await withClock(Clock.fixed(DateTime.utc(2026, 12, 31, 1)), () async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showClassroomDetailSheet(
                context,
                store: store,
                campus: 1,
                floorName: '主楼',
                room: _sampleRoom,
                initialDate: DateTime(2026, 12, 31),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pump();
      expect(find.text('正在加载教室课表…'), findsOneWidget);

      gate.complete();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('classroom-detail-prev-week')),
        findsOneWidget,
      );
      expect(find.text('重试'), findsOneWidget);

      fail = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('高等数学（一）'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('点击课程块展示完整详情与具体上下课时间，重叠安排可展开选择', (tester) async {
    final detail = _sampleDetail(
      sessions: const [
        ClassroomCourseSession(
          weekday: 1,
          startSection: 1,
          sectionCount: 2,
          name: '高等数学（一）',
        ),
        ClassroomCourseSession(
          weekday: 3,
          startSection: 5,
          sectionCount: 2,
          name: '离散数学实验',
        ),
        ClassroomCourseSession(
          weekday: 3,
          startSection: 6,
          sectionCount: 1,
          name: '临时答疑借用',
        ),
      ],
    );
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async => key is ClassroomDetailKey
          ? ReadResult<ClassroomDetail>(
              data: detail,
              resolvedRoute: ConnectionMode.direct,
            )
          : null;
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);

    await withClock(Clock.fixed(DateTime.utc(2026, 12, 31, 1)), () async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showClassroomDetailSheet(
                context,
                store: store,
                campus: 1,
                floorName: '主楼',
                room: _sampleRoom,
                initialDate: DateTime(2026, 12, 31),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      // 单门课程详情。
      await tester.tap(find.text('高等数学（一）'));
      await tester.pumpAndSettle();
      expect(find.text('2026年12月28日 · 星期一'), findsOneWidget);
      expect(find.text('第1–2节 · 08:00–09:35'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 重叠安排分组展开。
      await tester.tap(find.text('2项安排'));
      await tester.pumpAndSettle();
      expect(find.text('同一时段的排课或借用'), findsOneWidget);
      await tester.tap(find.text('临时答疑借用'));
      await tester.pumpAndSettle();
      expect(find.text('2026年12月30日 · 星期三'), findsOneWidget);
      expect(find.text('第6节 · 14:00–14:45'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  for (final size in [const Size(390, 844), const Size(1280, 760)]) {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      testWidgets(
        '渲染教室周课表无溢出 (${size.width.toInt()}x${size.height.toInt()} ${brightness.name})',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final client = FakeBridgeSessionClient()
            ..onFetchDynamicSlot = (key, _, _) async =>
                key is ClassroomDetailKey
                ? ReadResult<ClassroomDetail>(
                    data: _sampleDetail(),
                    resolvedRoute: ConnectionMode.direct,
                  )
                : null;
          final store = ResourceStore(client: client);
          addTearDown(store.dispose);

          await withClock(Clock.fixed(DateTime.utc(2026, 12, 31, 1)), () async {
            await tester.pumpWidget(
              _wrap(
                Builder(
                  builder: (context) => TextButton(
                    onPressed: () => showClassroomDetailSheet(
                      context,
                      store: store,
                      campus: 1,
                      floorName: '主楼',
                      room: _sampleRoom,
                      initialDate: DateTime(2026, 12, 31),
                    ),
                    child: const Text('打开'),
                  ),
                ),
                brightness: brightness,
              ),
            );
            await tester.tap(find.text('打开'));
            await tester.pumpAndSettle();
            expect(find.text('高等数学（一）'), findsOneWidget);
            expect(tester.takeException(), isNull);
          });
        },
      );
    }
  }

  testWidgets('独立 ClassroomContent 未传 onOpenRoom 时保留原有详情面板', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ClassroomContent(
          campus: 1,
          date: DateTime(2026, 12, 31),
          data: _sampleQuery(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('主102'));
    await tester.pumpAndSettle();
    expect(find.text('空闲节次'), findsOneWidget);
    expect(find.text('5,6,7,8'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
