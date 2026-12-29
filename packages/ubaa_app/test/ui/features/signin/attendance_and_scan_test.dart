import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/session/feature_actions.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_slot.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/coursework/signin_qr_sheet.dart';
import 'package:ubaa_app/src/ui/features/signin/page.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show AppSession, LocalAccount, SigninScanHandle;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/write_harness.dart';

// 2026-04-01 08:30 Asia/Shanghai == 2026-04-01 00:30 UTC（周三）
final _campusClock = Clock.fixed(DateTime.utc(2026, 4, 1, 0, 30));
final _scanButton = find.byKey(
  const ValueKey<String>('signin-standalone-scan'),
);

const _terms = <SigninTerm>[
  SigninTerm(
    code: '202520262',
    name: '2025-2026学年 春季学期',
    beginDate: '2026-02-23',
    endDate: '2026-06-28',
    isCurrent: true,
  ),
  SigninTerm(
    code: '202520261',
    name: '2025-2026学年 秋季学期',
    beginDate: '2025-09-01',
    endDate: '2026-01-18',
    isCurrent: false,
  ),
];

const _springCourses = <SigninCourse>[
  SigninCourse(
    courseId: 'course-os',
    courseName: '操作系统原理',
    teacherName: '张老师',
    beginDate: '2026-02-23',
    endDate: '2026-06-28',
  ),
  SigninCourse(
    courseId: 'course-net',
    courseName: '计算机网络',
    teacherName: '李教授',
    beginDate: '2026-02-23',
    endDate: '2026-06-28',
  ),
];

const _autumnCourses = <SigninCourse>[
  SigninCourse(
    courseId: 'course-algo',
    courseName: '算法设计与分析',
    teacherName: '王老师',
    beginDate: '2025-09-01',
    endDate: '2026-01-18',
  ),
];

const _osAttendance = SigninCourseAttendance(
  courseId: 'course-os',
  totalCount: 4,
  attendedCount: 1,
  absentCount: 2,
  unknownCount: 1,
  records: <SigninAttendanceRecord>[
    // 当前正在进行中（08:00–09:40，校园时间 08:30）：应显示「待签到」并提供扫码/二维码入口
    SigninAttendanceRecord(
      courseSchedId: 'sched-open',
      teachTime: '20260401',
      classBeginTime: '2026-04-01 08:00:00',
      classEndTime: '2026-04-01 09:40:00',
      signStatus: 0,
    ),
    // 已出勤
    SigninAttendanceRecord(
      courseSchedId: 'sched-attended',
      teachTime: '20260325',
      classBeginTime: '2026-03-25 08:00:00',
      classEndTime: '2026-03-25 09:40:00',
      signStatus: 1,
    ),
    // 已结束且未签到：应显示「缺勤」
    SigninAttendanceRecord(
      courseSchedId: 'sched-absent',
      teachTime: '20260318',
      classBeginTime: '2026-03-18 08:00:00',
      classEndTime: '2026-03-18 09:40:00',
      signStatus: 0,
    ),
    // 状态未知
    SigninAttendanceRecord(
      courseSchedId: 'sched-unknown',
      teachTime: '20260311',
      classBeginTime: '2026-03-11 08:00:00',
      classEndTime: '2026-03-11 09:40:00',
    ),
  ],
);

void main() {
  testWidgets('独立扫码签到在正常、空列表与上游不可用错误态均可点击且不弹错课确认', (tester) async {
    await withClock(_campusClock, () async {
      final targets = <String?>[];
      var mismatchPrompted = 0;

      Future<void> verifyScenario({
        required SlotState<ReadResult<List<SigninClass>>> state,
        required ActionResult result,
        required String expectedNotice,
      }) async {
        targets.clear();
        mismatchPrompted = 0;
        final client = FakeBridgeSessionClient();
        if (state.issue case final issue?) {
          client.onFetchCoreSlot = (id, _, _) async {
            if (id == CoreSlotId.signinToday) throw issue;
            return null;
          };
        }
        final store = ResourceStore(client: client);
        addTearDown(store.dispose);
        if (state.data != null) {
          store.signinToday.seed(state.data!, updatedAt: clock.now());
        } else if (state.issue != null) {
          store.signinToday.value = state;
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: UbaaTheme.light(),
            home: coordinatedShell(
              user: const UserSummary(username: 'synthetic'),
              store: store,
              onRefresh: () async {},
              onRetryFeature: (_) async {},
              onScanSignin: (target, confirmMismatch) async {
                targets.add(target);
                // target == null 时无需弹错课确认；即便调用方不触发也不应有弹窗。
                if (target != null) {
                  mismatchPrompted++;
                  await confirmMismatch();
                }
                return result;
              },
              onLogout: () async {},
              onLogoutAndClearAccount: () async {},
            ),
          ),
        );
        await openFeature(tester, FeatureId.signin);
        await tester.pumpAndSettle();

        expect(_scanButton, findsOneWidget);
        expect(tester.widget<FilledButton>(_scanButton).onPressed, isNotNull);
        await tester.tap(_scanButton);
        await tester.pumpAndSettle();

        expect(targets, [null]);
        expect(mismatchPrompted, 0);
        expect(find.textContaining('另一门课程'), findsNothing);
        expect(find.text(expectedNotice), findsOneWidget);
      }

      // 1. 正常已加载状态
      await verifyScenario(
        state: const SlotState(
          data: ReadResult(
            resolvedRoute: ConnectionMode.direct,
            data: <SigninClass>[
              SigninClass(
                courseId: 'c1',
                courseName: '高等数学',
                signinTarget: 's1',
                classBeginTime: '08:00',
                classEndTime: '09:40',
                signStatus: 0,
                signinEligibility: ActionEligibility.allowed,
              ),
            ],
          ),
        ),
        result: const ActionResult(
          operation: WriteOperation.signinCommitScan,
          success: true,
          message: '签到成功',
        ),
        expectedNotice: '签到成功',
      );

      // 2. 今日课程接口上游不可用（错误态）
      await verifyScenario(
        state: const SlotState(
          issue: UiError(
            code: UbaaErrorCode.upstreamUnavailable,
            title: '智慧教室服务暂不可用',
            message: '今日课程列表读取失败，请稍后重试',
            retryable: true,
          ),
        ),
        result: const ActionResult(
          operation: WriteOperation.signinCommitScan,
          success: true,
          message: '签到成功',
        ),
        expectedNotice: '签到成功',
      );
      expect(find.text('智慧教室服务暂不可用'), findsOneWidget);

      // 3. 今日没有课程（空态）+ 结果未知警告提示
      await verifyScenario(
        state: const SlotState(
          data: ReadResult(
            resolvedRoute: ConnectionMode.direct,
            data: <SigninClass>[],
          ),
        ),
        result: const ActionResult(
          operation: WriteOperation.signinCommitScan,
          success: true,
          message: '签到成功',
          issue: UiError(
            code: UbaaErrorCode.timeout,
            title: '刷新超时',
            message: '读取超时',
          ),
        ),
        expectedNotice: '签到已成功，课程状态暂未更新，请刷新查看。',
      );
    });
  });

  testWidgets('离线/禁止写入或扫码进行中时禁用独立扫码按钮，且无 store 时隐藏考勤标签', (tester) async {
    final slot = ResourceSlot<ReadResult<List<SigninClass>>>(
      staleTime: const Duration(minutes: 4),
      backing: ResourceBacking.memoryOnly,
    );
    addTearDown(slot.dispose);
    slot.seed(
      const ReadResult<List<SigninClass>>(
        resolvedRoute: ConnectionMode.direct,
        data: <SigninClass>[],
      ),
      updatedAt: DateTime.utc(2026, 4, 1),
    );

    final pending = Completer<ActionResult?>();
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: SigninPage(
            slot: slot,
            onRefresh: () async {},
            writesEnabled: false,
            signin: (
              fetchQr: null,
              saveQr: null,
              checkStatus: null,
              scan: (_, _) {
                calls++;
                return pending.future;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('考勤查询'), findsNothing);
    expect(tester.widget<FilledButton>(_scanButton).onPressed, isNull);

    // 恢复可写并验证并发防重入
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: SigninPage(
            slot: slot,
            onRefresh: () async {},
            writesEnabled: true,
            signin: (
              fetchQr: null,
              saveQr: null,
              checkStatus: null,
              scan: (_, _) {
                calls++;
                return pending.future;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(_scanButton);
    await tester.pump();
    await tester.tap(_scanButton, warnIfMissed: false);
    expect(calls, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    pending.completeError(
      const UiError(
        code: UbaaErrorCode.outcomeUnknown,
        title: '结果待核对',
        message: '签到结果待核对，请刷新课程列表确认',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('签到结果待核对，请刷新课程列表确认'), findsOneWidget);
  });

  testWidgets('考勤查询支持懒加载、切换学期、搜索、下钻详情筛选与进行中待签到操作', (tester) async {
    await withClock(_campusClock, () async {
      final fetchedCourseKeys = <String?>[];
      final fetchedDetailIds = <String>[];
      final qrTargets = <String>[];
      final scanTargets = <String?>[];

      final client = FakeBridgeSessionClient()
        ..onFetchDynamicSlot = (key, _, _) async => switch (key) {
          SigninAttendanceCoursesKey(:final termCode) => () {
            fetchedCourseKeys.add(termCode);
            final isAutumn = termCode == '202520261';
            return ReadResult<SigninAttendanceCourses>(
              resolvedRoute: ConnectionMode.direct,
              data: SigninAttendanceCourses(
                terms: _terms,
                selectedTermCode: isAutumn ? '202520261' : '202520262',
                courses: isAutumn ? _autumnCourses : _springCourses,
              ),
            );
          }(),
          SigninCourseAttendanceKey(:final courseId) => () {
            fetchedDetailIds.add(courseId);
            return const ReadResult<SigninCourseAttendance>(
              resolvedRoute: ConnectionMode.direct,
              data: _osAttendance,
            );
          }(),
          _ => null,
        };

      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      store.signinToday.seed(
        const ReadResult<List<SigninClass>>(
          resolvedRoute: ConnectionMode.direct,
          data: <SigninClass>[],
        ),
        updatedAt: clock.now(),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: coordinatedShell(
            user: const UserSummary(username: 'synthetic'),
            store: store,
            onRefresh: () async {},
            onRetryFeature: (_) async {},
            onFetchSigninQr: (target, _) async {
              qrTargets.add(target);
              return 'https://example.invalid/qr/$target';
            },
            onScanSignin: (target, _) async {
              scanTargets.add(target);
              return const ActionResult(
                operation: WriteOperation.signinCommitScan,
                success: true,
                message: '签到成功',
              );
            },
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
          ),
        ),
      );
      await openFeature(tester, FeatureId.signin);
      await tester.pumpAndSettle();

      // 默认在「今日课程」，尚未触发考勤查询加载
      expect(fetchedCourseKeys, isEmpty);

      // 切换到「考勤查询」
      await tester.tap(find.text('考勤查询'));
      await tester.pumpAndSettle();
      expect(fetchedCourseKeys, [null]);
      expect(find.text('2025-2026学年 春季学期'), findsOneWidget);
      expect(find.text('操作系统原理'), findsOneWidget);
      expect(find.text('张老师 · 2026-02-23 ~ 2026-06-28'), findsOneWidget);
      expect(find.text('计算机网络'), findsOneWidget);

      // 默认在最新学期（春季）：「下一学期」禁用，「上一学期」切到更早的秋季学期
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byTooltip('下一学期'),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byTooltip('上一学期'),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNotNull,
      );

      // 打开菜单时按最新学期优先排序
      await tester.tap(
        find.byKey(const ValueKey<String>('signin-attendance-term-menu')),
      );
      await tester.pumpAndSettle();
      final springItemTop = tester
          .getTopLeft(find.text('2025-2026学年 春季学期（当前）'))
          .dy;
      final autumnItemTop = tester.getTopLeft(find.text('2025-2026学年 秋季学期')).dy;
      expect(springItemTop, lessThan(autumnItemTop));

      // 通过菜单切到秋季学期
      await tester.tap(find.text('2025-2026学年 秋季学期'));
      await tester.pumpAndSettle();
      expect(fetchedCourseKeys, [null, '202520261']);
      expect(find.text('算法设计与分析'), findsOneWidget);
      expect(find.text('操作系统原理'), findsNothing);

      // 秋季是最早学期：「上一学期」禁用，「下一学期」切回较新的春季学期
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byTooltip('上一学期'),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byTooltip('下一学期'));
      await tester.pumpAndSettle();
      expect(find.text('操作系统原理'), findsOneWidget);

      // 按教师名搜索
      final searchField = find.byKey(
        const ValueKey<String>('resource-search-field'),
      );
      await tester.enterText(searchField, '李教授');
      await tester.pumpAndSettle();
      expect(find.text('计算机网络'), findsOneWidget);
      expect(find.text('操作系统原理'), findsNothing);

      // 清空搜索并进入「操作系统原理」考勤详情
      await tester.tap(find.byTooltip('清除搜索'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('操作系统原理'));
      await tester.pumpAndSettle();

      expect(fetchedDetailIds, ['course-os']);
      // 汇总卡片：应出勤 4、出勤 1、缺勤 1（排除进行中待签到）、出勤率 50%、脚注同时说明待签到与未知
      expect(find.text('应出勤'), findsOneWidget);
      expect(find.text('出勤率'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      expect(
        find.text('含 1 次待签到/未开始，未计入缺勤与出勤率；含 1 次未知状态，未计入出勤率'),
        findsOneWidget,
      );

      // 进行中的 signStatus == 0 显示「待签到」而非「缺勤」，并带扫码与二维码入口
      expect(find.text('4月1日 周三'), findsOneWidget);
      expect(find.text('待签到'), findsOneWidget);
      expect(find.text('3月25日 周三'), findsOneWidget);
      expect(find.text('3月18日 周三'), findsOneWidget);
      expect(find.text('未知'), findsOneWidget);

      // 打开进行中记录的二维码面板
      await tester.tap(find.byTooltip('上课二维码'));
      await tester.pumpAndSettle();
      expect(find.byType(SigninQrSheet), findsOneWidget);
      expect(qrTargets, ['sched-open']);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // 点击进行中记录的「上课」扫码按钮
      await tester.tap(find.widgetWithText(FilledButton, '上课'));
      await tester.pumpAndSettle();
      expect(scanTargets, ['sched-open']);
      expect(find.text('签到成功'), findsOneWidget);

      // 筛选「缺勤」：只保留已结束的缺勤记录（3月18日），不含进行中的待签到记录
      final filterBar = find.byType(SegmentedButton<SigninAttendanceFilter>);
      await tester.tap(
        find.descendant(of: filterBar, matching: find.text('缺勤')),
      );
      await tester.pumpAndSettle();
      expect(find.text('3月18日 周三'), findsOneWidget);
      expect(find.text('4月1日 周三'), findsNothing);
      expect(find.text('3月25日 周三'), findsNothing);

      // 筛选「出勤」：只保留 3月25日
      await tester.tap(
        find.descendant(of: filterBar, matching: find.text('出勤')),
      );
      await tester.pumpAndSettle();
      expect(find.text('3月25日 周三'), findsOneWidget);
      expect(find.text('3月18日 周三'), findsNothing);
    });
  });

  testWidgets('考勤详情无已知出勤/缺勤记录时出勤率显示 —', (tester) async {
    await withClock(_campusClock, () async {
      final client = FakeBridgeSessionClient()
        ..onFetchDynamicSlot = (key, _, _) async => switch (key) {
          SigninCourseAttendanceKey() =>
            const ReadResult<SigninCourseAttendance>(
              resolvedRoute: ConnectionMode.direct,
              data: SigninCourseAttendance(
                courseId: 'course-os',
                totalCount: 1,
                attendedCount: 0,
                absentCount: 0,
                unknownCount: 1,
                records: <SigninAttendanceRecord>[
                  SigninAttendanceRecord(
                    courseSchedId: 'sched-u',
                    teachTime: '20260311',
                    classBeginTime: '2026-03-11 08:00:00',
                    classEndTime: '2026-03-11 09:40:00',
                  ),
                ],
              ),
            ),
          _ => null,
        };
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: SigninAttendanceDetailPage(
            store: store,
            course: _springCourses.first,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('—'), findsOneWidget);
      expect(find.text('含 1 次未知状态，未计入出勤率'), findsOneWidget);
    });
  });

  testWidgets('仅含待签到/未开始记录时缺勤为 0 且出勤率显示 —', (tester) async {
    await withClock(_campusClock, () async {
      final client = FakeBridgeSessionClient()
        ..onFetchDynamicSlot = (key, _, _) async => switch (key) {
          SigninCourseAttendanceKey() =>
            const ReadResult<SigninCourseAttendance>(
              resolvedRoute: ConnectionMode.direct,
              data: SigninCourseAttendance(
                courseId: 'course-os',
                totalCount: 2,
                attendedCount: 0,
                absentCount: 2,
                unknownCount: 0,
                records: <SigninAttendanceRecord>[
                  SigninAttendanceRecord(
                    courseSchedId: 'sched-open',
                    teachTime: '20260401',
                    classBeginTime: '2026-04-01 08:00:00',
                    classEndTime: '2026-04-01 09:40:00',
                    signStatus: 0,
                  ),
                  SigninAttendanceRecord(
                    courseSchedId: 'sched-upcoming',
                    teachTime: '20260401',
                    classBeginTime: '2026-04-01 10:00:00',
                    classEndTime: '2026-04-01 11:40:00',
                    signStatus: 0,
                  ),
                ],
              ),
            ),
          _ => null,
        };
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: SigninAttendanceDetailPage(
            store: store,
            course: _springCourses.first,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('—'), findsOneWidget);
      expect(find.text('含 2 次待签到/未开始，未计入缺勤与出勤率'), findsOneWidget);
      expect(find.text('未开始'), findsOneWidget);
    });
  });

  testWidgets('清空业务缓存推进 cacheEpoch 后重绑动态槽位，且推送详情页实时响应 writesEnabled', (
    tester,
  ) async {
    await withClock(_campusClock, () async {
      var courseFetchCount = 0;
      var detailFetchCount = 0;
      final client = FakeBridgeSessionClient()
        ..onFetchDynamicSlot = (key, _, _) async => switch (key) {
          SigninAttendanceCoursesKey() => () {
            courseFetchCount++;
            return ReadResult<SigninAttendanceCourses>(
              resolvedRoute: ConnectionMode.direct,
              data: SigninAttendanceCourses(
                terms: _terms,
                selectedTermCode: '202520262',
                courses: courseFetchCount == 1
                    ? _springCourses
                    : const <SigninCourse>[
                        SigninCourse(
                          courseId: 'course-os',
                          courseName: '操作系统原理（已刷新）',
                          teacherName: '张老师',
                          beginDate: '2026-02-23',
                          endDate: '2026-06-28',
                        ),
                      ],
              ),
            );
          }(),
          SigninCourseAttendanceKey() => () {
            detailFetchCount++;
            return ReadResult<SigninCourseAttendance>(
              resolvedRoute: ConnectionMode.direct,
              data: detailFetchCount == 1
                  ? _osAttendance
                  : const SigninCourseAttendance(
                      courseId: 'course-os',
                      totalCount: 1,
                      attendedCount: 1,
                      absentCount: 0,
                      unknownCount: 0,
                      records: <SigninAttendanceRecord>[
                        SigninAttendanceRecord(
                          courseSchedId: 'sched-open',
                          teachTime: '20260401',
                          classBeginTime: '2026-04-01 08:00:00',
                          classEndTime: '2026-04-01 09:40:00',
                          signStatus: 1,
                        ),
                      ],
                    ),
            );
          }(),
          _ => null,
        };
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      store.signinToday.seed(
        const ReadResult<List<SigninClass>>(
          resolvedRoute: ConnectionMode.direct,
          data: <SigninClass>[],
        ),
        updatedAt: clock.now(),
      );

      var cacheEpoch = 0;
      var writesEnabled = true;
      late StateSetter setHostState;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return MaterialApp(
              theme: UbaaTheme.light(),
              home: Scaffold(
                body: SigninPage(
                  slot: store.signinToday,
                  store: store,
                  cacheEpoch: cacheEpoch,
                  initialTab: SigninTab.attendance,
                  writesEnabled: writesEnabled,
                  onRefresh: () async {},
                  signin: (
                    fetchQr: (_, _) async => 'https://example.invalid/qr',
                    saveQr: null,
                    checkStatus: null,
                    scan: (_, _) async => const ActionResult(
                      operation: WriteOperation.signinCommitScan,
                      success: true,
                      message: '签到成功',
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(courseFetchCount, 1);
      expect(find.text('操作系统原理'), findsOneWidget);

      // 下钻到详情页：当前可写，进行中课程显示扫码按钮
      await tester.tap(find.text('操作系统原理'));
      await tester.pumpAndSettle();
      expect(detailFetchCount, 1);
      expect(find.widgetWithText(FilledButton, '上课'), findsOneWidget);

      // 离线/禁止写入时，已推送的详情页应实时隐藏写入入口
      setHostState(() => writesEnabled = false);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, '上课'), findsNothing);
      expect(find.text('待签到'), findsOneWidget);

      // 恢复可写后重新显示写入入口
      setHostState(() => writesEnabled = true);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, '上课'), findsOneWidget);

      // 清空业务缓存并递增 cacheEpoch：推送中的详情页与底层课程列表均重绑槽位并重新加载
      store.clearBusinessSlots();
      setHostState(() => cacheEpoch++);
      await tester.pumpAndSettle();
      expect(detailFetchCount, 2);
      expect(courseFetchCount, 2);
      expect(find.text('100%'), findsOneWidget);

      // 详情页仍在栈顶时整树卸载不应触发已释放 notifier 异常
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  test('扫码签到与二维码轮询确认签到后仅自动刷新可见的考勤详情槽位，不重刷课程列表', () async {
    var coursesFetches = 0;
    var detailFetches = 0;
    var todaySigned = false;
    final client = FakeBridgeSessionClient()
      ..onFetchCoreSlot = (id, _, _) async {
        if (id == CoreSlotId.signinToday) {
          return ReadResult<List<SigninClass>>(
            resolvedRoute: ConnectionMode.direct,
            data: <SigninClass>[
              SigninClass(
                courseId: 'sched-open',
                courseName: '操作系统原理',
                signinTarget: 'sched-open',
                classBeginTime: '08:00',
                classEndTime: '09:40',
                signStatus: todaySigned ? 1 : 0,
                signinEligibility: ActionEligibility.allowed,
              ),
            ],
          );
        }
        return null;
      }
      ..onFetchDynamicSlot = (key, _, _) async => switch (key) {
        SigninAttendanceCoursesKey() => () {
          coursesFetches++;
          return const ReadResult<SigninAttendanceCourses>(
            resolvedRoute: ConnectionMode.direct,
            data: SigninAttendanceCourses(
              terms: _terms,
              selectedTermCode: '202520262',
              courses: _springCourses,
            ),
          );
        }(),
        SigninCourseAttendanceKey() => () {
          detailFetches++;
          return const ReadResult<SigninCourseAttendance>(
            resolvedRoute: ConnectionMode.direct,
            data: _osAttendance,
          );
        }(),
        _ => null,
      };

    final session = AppSession(
      configDir: '/tmp/ubaa-signin-invalidate-dynamic',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);

    final coursesSlot = session.store
        .dynamicSlot<ReadResult<SigninAttendanceCourses>>(
          const SigninAttendanceCoursesKey(),
        );
    final detailSlot = session.store
        .dynamicSlot<ReadResult<SigninCourseAttendance>>(
          const SigninCourseAttendanceKey('course-os'),
        );
    final releaseCourses = coursesSlot.retainVisibility();
    final releaseDetail = detailSlot.retainVisibility();
    addTearDown(() {
      releaseCourses();
      releaseDetail();
    });

    await session.store.refreshDynamicSlot<ReadResult<SigninAttendanceCourses>>(
      const SigninAttendanceCoursesKey(),
      forceRefresh: true,
    );
    await session.store.refreshDynamicSlot<ReadResult<SigninCourseAttendance>>(
      const SigninCourseAttendanceKey('course-os'),
      forceRefresh: true,
    );
    expect(coursesFetches, 1);
    expect(detailFetches, 1);

    // 1. 扫码签到提交后刷新可见的详情槽位，且仅将课程列表槽位标脏而不自动重刷
    final handle = _FakeSigninScanHandle();
    await session.current.commitScan(handle, 'qr-payload');
    await Future<void>.delayed(Duration.zero);
    expect(detailFetches, 2);
    expect(coursesFetches, 1);
    expect(coursesSlot.value.stale, isTrue);

    // 2. 二维码轮询未签到时不触发刷新；确认已签到（signStatus == 1）时刷新详情槽位
    todaySigned = false;
    expect(await session.current.checkSigninSigned('sched-open'), isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(detailFetches, 2);

    todaySigned = true;
    expect(await session.current.checkSigninSigned('sched-open'), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(detailFetches, 3);
    expect(coursesFetches, 1);
  });

  testWidgets('切换今日课程与考勤查询时动态更新刷新回调与同步槽位', (tester) async {
    await withClock(_campusClock, () async {
      final refreshedSlots = <String>[];
      final client = FakeBridgeSessionClient()
        ..onFetchDynamicSlot = (key, force, _) async {
          if (key is SigninAttendanceCoursesKey) {
            if (force) refreshedSlots.add('attendance');
            return const ReadResult<SigninAttendanceCourses>(
              resolvedRoute: ConnectionMode.direct,
              data: SigninAttendanceCourses(
                terms: _terms,
                selectedTermCode: '202520262',
                courses: _springCourses,
              ),
            );
          }
          return null;
        };
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      store.signinToday.seed(
        const ReadResult<List<SigninClass>>(
          resolvedRoute: ConnectionMode.direct,
          data: <SigninClass>[],
        ),
        updatedAt: clock.now(),
      );

      Future<void> Function()? registeredRefresh;
      ResourceSlot<dynamic>? registeredSlot;

      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: Scaffold(
            body: SigninPage(
              slot: store.signinToday,
              store: store,
              onRefresh: () async => refreshedSlots.add('today'),
              onRegisterRefresh: (action) => registeredRefresh = action,
              onSyncSlotChanged: (slot) => registeredSlot = slot,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(identical(registeredSlot, store.signinToday), isTrue);
      await registeredRefresh!.call();
      expect(refreshedSlots, ['today']);

      await tester.tap(find.text('考勤查询'));
      await tester.pumpAndSettle();
      expect(
        identical(
          registeredSlot,
          store.dynamicSlot<ReadResult<SigninAttendanceCourses>>(
            const SigninAttendanceCoursesKey(),
          ),
        ),
        isTrue,
      );
      await registeredRefresh!.call();
      expect(refreshedSlots, ['today', 'attendance']);

      await tester.tap(find.text('今日课程'));
      await tester.pumpAndSettle();
      expect(identical(registeredSlot, store.signinToday), isTrue);
    });
  });
}

final class _FakeSigninScanHandle implements SigninScanHandle {
  @override
  Future<ActionResult> commit(String qrContent) async => const ActionResult(
    operation: WriteOperation.signinCommitScan,
    success: true,
    message: '签到成功',
  );

  @override
  void cancel() {}
}
