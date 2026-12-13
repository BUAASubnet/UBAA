import 'dart:async';

import 'package:ubaa_ui/src/features/evaluation/detail_list.dart';
import 'package:ubaa_ui/src/features/evaluation/detail_view.dart';
import 'package:ubaa_ui/src/common/detail_paging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../../support/write_harness.dart';
import '../../support/navigation.dart';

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
    final snapshots = <FeatureId, FeatureSnapshot>{
      for (final feature in FeatureId.values)
        feature: FeatureSnapshot(
          feature: feature,
          status: FeatureLoadStatus.success,
          summary: '已加载',
          details: feature == FeatureId.evaluation
              ? const <FeatureDetail>[
                  FeatureDetail(
                    title: '课程 A',
                    subtitle: '教师 A',
                    presentation: EvaluationCoursePresentation(
                      courseId: '展示课程编号',
                      isEvaluated: false,
                    ),
                    fields: <FeatureField>[
                      FeatureField(label: '展示状态（已改名）', value: '已评'),
                      FeatureField(label: '展示任务（已改名）', value: 'wrong-task'),
                      FeatureField(label: '展示问卷（已改名）', value: 'wrong-form'),
                    ],
                    actions: <FeatureAction>[
                      EvaluationSubmitAction(
                        eligibility: ActionEligibility.allowed,
                        target: expectedTarget,
                      ),
                    ],
                  ),
                ]
              : const <FeatureDetail>[],
        ),
    };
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
          snapshots: snapshots,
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
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '提交评教'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.byTooltip('课程详情'));
    await tester.pumpAndSettle();
    expect(find.text('wrong-task'), findsOneWidget);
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
    await tester.pumpAndSettle();
    expect(submitCalls, 1);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '提交评教'))
          .onPressed,
      isNull,
    );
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
    final snapshots = <FeatureId, FeatureSnapshot>{
      for (final feature in FeatureId.values)
        feature: FeatureSnapshot(
          feature: feature,
          status: FeatureLoadStatus.success,
          summary: '已加载',
          details: feature == FeatureId.evaluation
              ? const <FeatureDetail>[
                  FeatureDetail(
                    title: '课程 A',
                    subtitle: '教师 A',
                    fields: <FeatureField>[
                      FeatureField(label: '状态', value: '待评'),
                      FeatureField(label: '课程 ID', value: 'course-shared'),
                      FeatureField(label: '任务 ID', value: 'task-a'),
                      FeatureField(label: '问卷 ID', value: 'questionnaire-a'),
                      FeatureField(label: '课程代码', value: 'KA'),
                      FeatureField(label: '模型 ID', value: 'MA'),
                    ],
                    actions: <FeatureAction>[
                      EvaluationSubmitAction(
                        eligibility: ActionEligibility.allowed,
                        target: firstTarget,
                      ),
                    ],
                  ),
                  FeatureDetail(
                    title: '课程 B',
                    subtitle: '教师 B',
                    fields: <FeatureField>[
                      FeatureField(label: '状态', value: '待评'),
                      FeatureField(label: '课程 ID', value: 'course-shared'),
                      FeatureField(label: '任务 ID', value: 'task-b'),
                      FeatureField(label: '问卷 ID', value: 'questionnaire-b'),
                      FeatureField(label: '课程代码', value: 'KB'),
                      FeatureField(label: '模型 ID', value: 'MB'),
                    ],
                    actions: <FeatureAction>[
                      EvaluationSubmitAction(
                        eligibility: ActionEligibility.allowed,
                        target: secondTarget,
                      ),
                    ],
                  ),
                ]
              : const <FeatureDetail>[],
        ),
    };
    var submitCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          snapshots: snapshots,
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

    expect(find.text('待评 2 门'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '提交评教'))
          .onPressed,
      isNull,
    );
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
    await tester.pumpAndSettle();
    expect(submitCalls, 1);
    expect(find.text('评教结果已提交，请刷新确认'), findsOneWidget);
  });

  testWidgets('评教 denied unknown 或缺少 action 时均不可提交', (tester) async {
    const target = EvaluationSubmitTarget(
      rwid: 'task-safe',
      wjid: 'questionnaire-safe',
      kcdm: 'course-safe',
    );
    final snapshots = <FeatureId, FeatureSnapshot>{
      for (final feature in FeatureId.values)
        feature: FeatureSnapshot(
          feature: feature,
          status: FeatureLoadStatus.success,
          summary: '已加载',
          details: feature == FeatureId.evaluation
              ? const <FeatureDetail>[
                  FeatureDetail(
                    title: '明确拒绝',
                    fields: <FeatureField>[
                      FeatureField(label: '状态', value: '待评'),
                      FeatureField(label: '课程 ID', value: 'denied'),
                      FeatureField(label: '任务 ID', value: 'task-safe'),
                      FeatureField(label: '问卷 ID', value: 'questionnaire-safe'),
                      FeatureField(label: '课程代码', value: 'course-safe'),
                      FeatureField(label: '模型 ID', value: 'model-safe'),
                    ],
                    actions: <FeatureAction>[
                      EvaluationSubmitAction(
                        eligibility: ActionEligibility.denied,
                        target: target,
                      ),
                    ],
                  ),
                  FeatureDetail(
                    title: '状态未知',
                    fields: <FeatureField>[
                      FeatureField(label: '状态', value: '待评'),
                      FeatureField(label: '课程 ID', value: 'unknown'),
                      FeatureField(label: '任务 ID', value: 'task-safe'),
                      FeatureField(label: '问卷 ID', value: 'questionnaire-safe'),
                      FeatureField(label: '课程代码', value: 'course-safe'),
                      FeatureField(label: '模型 ID', value: 'model-safe'),
                    ],
                    actions: <FeatureAction>[
                      EvaluationSubmitAction(
                        eligibility: ActionEligibility.unknown,
                        target: target,
                      ),
                    ],
                  ),
                  FeatureDetail(
                    title: '没有 typed action',
                    fields: <FeatureField>[
                      FeatureField(label: '状态', value: '待评'),
                      FeatureField(label: '课程 ID', value: 'missing-action'),
                      FeatureField(label: '任务 ID', value: 'task-safe'),
                      FeatureField(label: '问卷 ID', value: 'questionnaire-safe'),
                      FeatureField(label: '课程代码', value: 'course-safe'),
                      FeatureField(label: '模型 ID', value: 'model-safe'),
                    ],
                  ),
                ]
              : const <FeatureDetail>[],
        ),
    };
    var submitCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          snapshots: snapshots,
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
      final snapshots = <FeatureId, FeatureSnapshot>{
        for (final feature in FeatureId.values)
          feature: FeatureSnapshot(
            feature: feature,
            status: FeatureLoadStatus.success,
            summary: '已加载',
            details: feature == FeatureId.evaluation
                ? const <FeatureDetail>[
                    FeatureDetail(
                      title: '回读课程',
                      actions: <FeatureAction>[
                        EvaluationSubmitAction(
                          eligibility: ActionEligibility.allowed,
                          target: target,
                        ),
                      ],
                    ),
                  ]
                : const <FeatureDetail>[],
          ),
      };
      var submitCalls = 0;
      var completedCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: coordinatedShell(
            user: const UserSummary(username: 'student'),
            snapshots: snapshots,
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
  registerSubmitCase(
    name: '评教上游变更错误直接反馈且不重发',
    error: const UiError(
      code: UbaaErrorCode.upstreamChanged,
      title: '提交失败',
      message: '上游状态已变化',
    ),
    expectsCompletion: false,
    expectedMessage: '上游状态已变化',
  );
}

void main() {
  testWidgets('评教资格只使用当前完整在线结果', (tester) async {
    for (final (status, origin, complete, allowed) in [
      (FeatureLoadStatus.stale, DataOrigin.online, true, false),
      (FeatureLoadStatus.success, DataOrigin.persisted, true, false),
      (FeatureLoadStatus.success, DataOrigin.online, false, false),
      (FeatureLoadStatus.success, DataOrigin.online, true, true),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EvaluationDetailView(
              snapshot: FeatureSnapshot(
                feature: FeatureId.evaluation,
                status: status,
                details: const [
                  FeatureDetail(
                    title: '待评课程',
                    presentation: EvaluationCoursePresentation(
                      courseId: 'fixture',
                      isEvaluated: false,
                    ),
                    actions: [
                      EvaluationSubmitAction(
                        eligibility: ActionEligibility.allowed,
                        target: EvaluationSubmitTarget(
                          rwid: 'r',
                          wjid: 'w',
                          kcdm: 'k',
                        ),
                      ),
                    ],
                  ),
                ],
                evidence: DataEvidence(
                  accountId: 'fixture',
                  origin: origin,
                  fetchedAt: DateTime.utc(2026, 12, 8),
                  complete: complete,
                  savedForOffline: true,
                ),
              ),
              onBack: () {},
              onRetry: () async {},
              onSubmit: (_) async => null,
            ),
          ),
        ),
      );
      expect(
        tester
            .widget<EvaluationDetailList>(find.byType(EvaluationDetailList))
            .writesEnabled,
        allowed,
      );
    }
  });

  testWidgets('评教底栏未选禁用、全选提交两门且已评分组可展开', (tester) async {
    const targets = [
      EvaluationSubmitTarget(rwid: 'a', wjid: 'qa', kcdm: 'ca'),
      EvaluationSubmitTarget(rwid: 'b', wjid: 'qb', kcdm: 'cb'),
    ];
    final submitted = <List<EvaluationSubmitTarget>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EvaluationDetailList(
            paging: const FeatureDetailPaging(),
            filter: '',
            writesEnabled: true,
            onSubmit: (targets) async {
              submitted.add(targets);
              return null;
            },
            details: [
              const FeatureDetail(
                title: '已评课程',
                presentation: EvaluationCoursePresentation(
                  courseId: 'done',
                  isEvaluated: true,
                ),
              ),
              for (var i = 0; i < targets.length; i++)
                FeatureDetail(
                  title: '待评课程$i',
                  presentation: EvaluationCoursePresentation(
                    courseId: 'pending$i',
                    isEvaluated: false,
                  ),
                  actions: [
                    EvaluationSubmitAction(
                      target: targets[i],
                      eligibility: ActionEligibility.allowed,
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final submit = find.widgetWithText(FilledButton, '提交评教');
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    expect(find.text('待评 2 门'), findsOneWidget);
    expect(find.text('已评课程'), findsNothing);
    expect(
      tester.getTopLeft(find.text('待评课程0')).dy,
      lessThan(tester.getTopLeft(find.text('已评 1 门')).dy),
    );
    final bottom = tester.getRect(submit).bottom;
    await tester.tap(find.text('已评 1 门'));
    await tester.pumpAndSettle();
    expect(find.text('已评课程'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '全选'));
    await tester.pumpAndSettle();
    final batch = find.widgetWithText(FilledButton, '提交 2 门');
    expect(tester.widget<FilledButton>(batch).onPressed, isNotNull);
    expect(tester.getRect(batch).bottom, bottom);
    expect(find.text('已选 2 门'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消全选'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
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

  _registerEvaluationWriteTests();
}
