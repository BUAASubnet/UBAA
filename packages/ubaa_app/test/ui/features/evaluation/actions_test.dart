import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_slot.dart';
import 'package:ubaa_app/src/ui/features/evaluation/course_list.dart';
import 'package:ubaa_app/src/ui/features/evaluation/page.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show CoreSlotId, ResourceBacking, ResourceStore;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

import '../../support/write_harness.dart';

String _courseId(EvaluationSubmitTarget t) =>
    '${t.rwid}_${t.wjid}_${t.kcdm}_${t.bpdm ?? ''}';

EvaluationCourse _course(
  String name,
  String teacher, {
  required EvaluationSubmitTarget? target,
  ActionEligibility eligibility = ActionEligibility.allowed,
  bool evaluated = false,
  String? id,
}) => EvaluationCourse(
  id: id ?? (target == null ? name : _courseId(target)),
  kcmc: name,
  bpmc: teacher,
  isEvaluated: evaluated,
  submitEligibility: eligibility,
  submitTarget: target,
);

ReadResult<EvaluationCoursesResponse> _responseResult(
  List<EvaluationCourse> courses, {
  DataOrigin origin = DataOrigin.online,
  bool complete = true,
  List<String> failedScopes = const [],
}) {
  final evaluated = courses.where((c) => c.isEvaluated).length;
  return ReadResult<EvaluationCoursesResponse>(
    data: EvaluationCoursesResponse(
      failedScopes: failedScopes,
      courses: courses,
      progress: EvaluationProgress(
        totalCourses: courses.length,
        evaluatedCourses: evaluated,
        pendingCourses: courses.length - evaluated,
      ),
    ),
    resolvedRoute: ConnectionMode.direct,
    evidence: DataEvidence(
      accountId: 'student',
      origin: origin,
      fetchedAt: DateTime.utc(2026, 12, 8),
      complete: complete,
      savedForOffline: true,
    ),
  );
}

ResourceStore _storeWithEvaluation(List<EvaluationCourse> courses) {
  final result = _responseResult(courses);
  final client = FakeBridgeSessionClient(accountId: 'student')
    ..remoteCoreData[CoreSlotId.evaluation] = result;
  final store = ResourceStore(client: client);
  store.evaluation.seed(result, updatedAt: DateTime.now(), stale: false);
  return store;
}

void _registerEvaluationWriteTests() {
  testWidgets('评教课程行只消费 typed action 且展示字段改名不改变提交目标', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(834, 1210);
    await tester.binding.setSurfaceSize(const Size(834, 1210));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const expectedTarget = EvaluationSubmitTarget(
      rwid: 'task-1',
      wjid: 'questionnaire-1',
      kcdm: 'K1',
      bpdm: 'teacher-1',
    );
    final store = _storeWithEvaluation([
      _course('课程 A', '教师 A', target: expectedTarget),
    ]);
    addTearDown(store.dispose);
    var submitCalls = 0;
    final submit = Completer<ActionResult>();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onSubmitEvaluation: (targets) async {
            submitCalls++;
            expect(targets, hasLength(1));
            expect(targets.single.rwid, 'task-1');
            expect(targets.single.wjid, 'questionnaire-1');
            expect(targets.single.kcdm, 'K1');
            expect(targets.single.bpdm, 'teacher-1');
            return submit.future;
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await tester.tap(find.byIcon(UiDestination.study.icon));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.evaluation);
    await tester.pumpAndSettle();
    expect(find.byType(DataTable), findsNothing);
    expect(find.text('一键评教'), findsOneWidget);
    await tester.tap(find.byTooltip('课程详情'));
    await tester.pumpAndSettle();
    expect(find.text('教师 A'), findsWidgets);
    expect(submitCalls, 0);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey<String>('evaluation-${expectedTarget.selectionKey}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '提交评教'));
    await tester.pumpAndSettle();
    expect(submitCalls, 0);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(submitCalls, 0);
    await tester.tap(find.widgetWithText(FilledButton, '提交评教'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认提交'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(submitCalls, 1);
    expect(find.text('正在提交评教…'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsWidgets);
    expect(find.widgetWithText(FilledButton, '提交评教'), findsNothing);
    submit.complete(
      const ActionResult(
        operation: WriteOperation.evaluationSubmitCourses,
        success: true,
        message: '评教结果已提交，请刷新确认',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('评教结果已提交，请刷新确认'), findsOneWidget);
  });

  testWidgets('评教可显式勾选多门待评课程后批量弹窗确认', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const firstTarget = EvaluationSubmitTarget(
      rwid: 'task-a',
      wjid: 'questionnaire-a',
      kcdm: 'KA',
      bpdm: 'teacher-a',
    );
    const secondTarget = EvaluationSubmitTarget(
      rwid: 'task-b',
      wjid: 'questionnaire-b',
      kcdm: 'KB',
      bpdm: 'teacher-b',
    );
    final store = _storeWithEvaluation([
      _course('课程 A', '教师 A', target: firstTarget),
      _course('课程 B', '教师 B', target: secondTarget),
    ]);
    addTearDown(store.dispose);
    var submitCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onSubmitEvaluation: (targets) async {
            submitCalls++;
            expect(targets.map((target) => target.selectionKey), <String>[
              firstTarget.selectionKey,
              secondTarget.selectionKey,
            ]);
            return const ActionResult(
              operation: WriteOperation.evaluationSubmitCourses,
              success: true,
              message: '评教结果已提交，请刷新确认',
            );
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await tester.tap(find.byIcon(UiDestination.study.icon));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.evaluation);
    await tester.pumpAndSettle();

    expect(find.text('待评 2 门'), findsWidgets);
    expect(find.text('一键评教'), findsOneWidget);
    final first = find.byKey(
      ValueKey<String>('evaluation-${firstTarget.selectionKey}'),
    );
    final second = find.byKey(
      ValueKey<String>('evaluation-${secondTarget.selectionKey}'),
    );
    await tester.ensureVisible(first);
    await tester.tap(first);
    await tester.ensureVisible(second);
    await tester.tap(second);
    await tester.pumpAndSettle();
    expect(find.text('已选 2 门'), findsOneWidget);
    await tester.tap(find.text('提交 2 门'));
    await tester.pumpAndSettle();
    expect(submitCalls, 0);
    await tester.tap(find.text('确认提交'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(submitCalls, 1);
    expect(find.text('评教结果已提交，请刷新确认'), findsOneWidget);
  });

  testWidgets('评教 denied unknown 或缺少 target 时均不可提交', (tester) async {
    const target = EvaluationSubmitTarget(
      rwid: 'task-safe',
      wjid: 'questionnaire-safe',
      kcdm: 'course-safe',
    );
    final store = _storeWithEvaluation([
      _course(
        '明确拒绝',
        '教师',
        target: target,
        eligibility: ActionEligibility.denied,
        id: 'denied',
      ),
      _course(
        '状态未知',
        '教师',
        target: target,
        eligibility: ActionEligibility.unknown,
        id: 'unknown',
      ),
      _course(
        '没有 typed target',
        '教师',
        target: null,
        eligibility: ActionEligibility.allowed,
        id: 'missing-target',
      ),
    ]);
    addTearDown(store.dispose);
    var submitCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onSubmitEvaluation: (_) async {
            submitCalls++;
            throw StateError('不可到达');
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );

    await tester.tap(find.byIcon(UiDestination.study.icon));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.evaluation);
    await tester.pumpAndSettle();

    expect(find.text('提交评教'), findsNothing);
    expect(find.text('一键评教'), findsNothing);
    expect(submitCalls, 0);
  });

  void registerSubmitCase({
    required String name,
    ActionResult? result,
    UiError? error,
    required bool expectsCompletion,
    String? expectedMessage,
  }) {
    testWidgets(name, (tester) async {
      const target = EvaluationSubmitTarget(
        rwid: 'task-readback',
        wjid: 'questionnaire-readback',
        kcdm: 'course-readback',
      );
      final store = _storeWithEvaluation([
        _course('回读课程', '教师', target: target),
      ]);
      addTearDown(store.dispose);
      var submitCalls = 0;
      var completedCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: coordinatedShell(
            user: const UserSummary(username: 'student'),
            store: store,
            onRefresh: () async {},
            onRetryFeature: (_) async {},
            onSubmitEvaluation: (_) async {
              submitCalls++;
              if (error case final value?) throw value;
              return result!;
            },
            onWriteCompleted: (_) async => completedCalls++,
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
          ),
        ),
      );

      await tester.tap(find.byIcon(UiDestination.study.icon));
      await tester.pumpAndSettle();
      await openFeature(tester, FeatureId.evaluation);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey<String>('evaluation-${target.selectionKey}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '提交评教'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认提交'));
      await tester.pumpAndSettle();

      expect(submitCalls, 1);
      expect(completedCalls, expectsCompletion ? 1 : 0);
      if (result?.evaluationResult?.outcomeUnknown == true ||
          error?.action == UiErrorAction.verify) {
        expect(find.widgetWithText(FilledButton, '提交评教'), findsNothing);
        expect(find.textContaining('重试'), findsNothing);
      }
      if (expectedMessage case final message?) {
        expect(find.text(message), findsOneWidget);
      }
    });
  }

  registerSubmitCase(
    name: '评教确定成功恰好触发一次完成回调',
    result: const ActionResult(
      operation: WriteOperation.evaluationSubmitCourses,
      success: true,
      message: '评教已提交',
      evaluationResult: EvaluationBatchResult(
        items: <EvaluationCourseResult>[],
        success: true,
        outcomeUnknown: false,
      ),
    ),
    expectsCompletion: true,
    expectedMessage: '评教已提交',
  );
  registerSubmitCase(
    name: '评教部分失败不触发完成回调并显示服务端原因',
    result: const ActionResult(
      operation: WriteOperation.evaluationSubmitCourses,
      success: false,
      message: '部分课程未提交',
      evaluationResult: EvaluationBatchResult(
        items: <EvaluationCourseResult>[
          EvaluationCourseResult(
            target: EvaluationSubmitTarget(
              rwid: 'task-success',
              wjid: 'questionnaire-success',
              kcdm: 'course-success',
            ),
            courseName: '成功课程',
            outcome: EvaluationCourseOutcome.success,
            message: '已提交',
          ),
          EvaluationCourseResult(
            target: EvaluationSubmitTarget(
              rwid: 'task-failure',
              wjid: 'questionnaire-failure',
              kcdm: 'course-failure',
            ),
            courseName: '失败课程',
            outcome: EvaluationCourseOutcome.failure,
            message: '未提交',
          ),
        ],
        success: false,
        outcomeUnknown: false,
      ),
    ),
    expectsCompletion: false,
    expectedMessage: '部分课程未提交',
  );
  registerSubmitCase(
    name: '评教按逐门未知回执提示核对，既不重提也不另行刷新',
    result: const ActionResult(
      operation: WriteOperation.evaluationSubmitCourses,
      success: false,
      message: '部分或全部评教未提交成功',
      evaluationResult: EvaluationBatchResult(
        success: false,
        outcomeUnknown: true,
        items: [
          EvaluationCourseResult(
            target: EvaluationSubmitTarget(
              rwid: 'task-readback',
              wjid: 'questionnaire-readback',
              kcdm: 'course-readback',
            ),
            courseName: '课程',
            outcome: EvaluationCourseOutcome.outcomeUnknown,
            message: '评教提交超时，结果未知，请刷新课程后核对，勿重复提交',
          ),
        ],
      ),
    ),
    expectsCompletion: false,
    expectedMessage: '评教提交超时，结果未知，请刷新课程后核对，勿重复提交',
  );
  registerSubmitCase(
    name: '评教抛出 outcomeUnknown 不自动重试且展示核对提示',
    error: const UiError(
      code: UbaaErrorCode.outcomeUnknown,
      title: '结果待核对',
      message: '结果未确认，请刷新后查看，勿重复提交',
    ),
    expectsCompletion: false,
    expectedMessage: '结果未确认，请刷新后查看，勿重复提交',
  );
}

void main() {
  testWidgets('评教资格只使用当前完整在线结果', (tester) async {
    const target = EvaluationSubmitTarget(rwid: 'r', wjid: 'w', kcdm: 'k');
    for (final (stale, origin, complete, allowed) in [
      (true, DataOrigin.online, true, false),
      (false, DataOrigin.persisted, true, false),
      (false, DataOrigin.online, false, false),
      (false, DataOrigin.online, true, true),
    ]) {
      final slot = ResourceSlot<ReadResult<EvaluationCoursesResponse>>(
        staleTime: const Duration(minutes: 15),
        backing: ResourceBacking.sqliteBacked,
      );
      addTearDown(slot.dispose);
      slot.seed(
        _responseResult(
          [_course('待评课程', '教师', target: target)],
          origin: origin,
          complete: complete,
        ),
        updatedAt: DateTime.utc(2026, 12, 8),
        stale: stale,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EvaluationPage(
              slot: slot,
              onRefresh: () async {},
              onSubmit: (_) async => null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<EvaluationCourseList>(find.byType(EvaluationCourseList))
            .canExecuteWrites,
        allowed,
      );
      expect(find.text('一键评教'), allowed ? findsOneWidget : findsNothing);
    }
  });

  testWidgets('评教底栏支持一键评教全部待评、全选与已评分组展开', (tester) async {
    const targets = [
      EvaluationSubmitTarget(rwid: 'a', wjid: 'qa', kcdm: 'ca'),
      EvaluationSubmitTarget(rwid: 'b', wjid: 'qb', kcdm: 'cb'),
    ];
    final submitted = <List<EvaluationSubmitTarget>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EvaluationCourseList(
            canExecuteWrites: true,
            onSubmit: (targets) async {
              submitted.add(targets);
              return null;
            },
            response: EvaluationCoursesResponse(
              failedScopes: const [],
              progress: const EvaluationProgress(
                totalCourses: 3,
                evaluatedCourses: 1,
                pendingCourses: 2,
              ),
              courses: [
                _course(
                  '已评课程',
                  '教师',
                  target: null,
                  evaluated: true,
                  id: 'done',
                ),
                for (var i = 0; i < targets.length; i++)
                  _course('待评课程$i', '教师$i', target: targets[i]),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final oneClick = find.text('一键评教');
    expect(oneClick, findsOneWidget);
    expect(find.text('待评 2 门'), findsWidgets);
    expect(find.text('已评课程'), findsNothing);
    await tester.tap(find.text('已评 1 门'));
    await tester.pumpAndSettle();
    expect(find.text('已评课程'), findsOneWidget);
    // 未勾选时直接点击一键评教，应提交全部 2 门待评课程。
    await tester.tap(oneClick);
    await tester.pumpAndSettle();
    expect(
      submitted.single.map((t) => t.selectionKey),
      targets.map((t) => t.selectionKey),
    );
    submitted.clear();
    // 勾选后切换为提交已选，取消全选后恢复一键评教。
    await tester.tap(find.widgetWithText(TextButton, '全选'));
    await tester.pumpAndSettle();
    final batch = find.widgetWithText(FilledButton, '提交 2 门');
    expect(tester.widget<FilledButton>(batch).onPressed, isNotNull);
    expect(find.text('已选 2 门'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消全选'));
    await tester.pumpAndSettle();
    expect(find.text('一键评教'), findsOneWidget);
    expect(submitted, isEmpty);
    await tester.tap(find.widgetWithText(TextButton, '全选'));
    await tester.pumpAndSettle();
    await tester.tap(batch);
    await tester.pumpAndSettle();
    expect(
      submitted.single.map((t) => t.selectionKey),
      targets.map((t) => t.selectionKey),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('评教提交中底栏实时展示当前课程与进度条', (tester) async {
    const targets = [
      EvaluationSubmitTarget(rwid: 'a', wjid: 'qa', kcdm: 'ca'),
      EvaluationSubmitTarget(rwid: 'b', wjid: 'qb', kcdm: 'cb'),
    ];
    final progress = ValueNotifier<EvaluationSubmitProgress?>(
      const EvaluationSubmitProgress(
        completed: 0,
        total: 2,
        currentCourse: '编译技术',
      ),
    );
    addTearDown(progress.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EvaluationCourseList(
            canExecuteWrites: true,
            writeBusy: true,
            submitProgress: progress,
            onSubmit: (_) async => null,
            response: EvaluationCoursesResponse(
              failedScopes: const [],
              progress: const EvaluationProgress(
                totalCourses: 2,
                evaluatedCourses: 0,
                pendingCourses: 2,
              ),
              courses: [
                _course('编译技术', '教师A', target: targets[0]),
                _course('操作系统', '教师B', target: targets[1]),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('正在评教：编译技术'), findsOneWidget);
    expect(find.text('0 / 2'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.0,
    );

    progress.value = const EvaluationSubmitProgress(
      completed: 1,
      total: 2,
      currentCourse: '操作系统',
    );
    await tester.pump();
    expect(find.text('正在评教：操作系统'), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.5,
    );

    progress.value = const EvaluationSubmitProgress(completed: 2, total: 2);
    await tester.pump();
    expect(find.text('正在核对评教结果…'), findsOneWidget);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      1.0,
    );
  });

  _registerEvaluationWriteTests();
}
