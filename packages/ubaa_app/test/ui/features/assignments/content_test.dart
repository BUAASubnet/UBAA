import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_slot.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/coursework/assignment_content.dart'
    show AssignmentCard;
import 'package:ubaa_app/src/ui/features/coursework/page.dart';
import 'package:ubaa_app/src/ui/features/signin/page.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import '../../support/home_shell_harness.dart';

void main() {
  // 固定在签到窗口内（北京时间 08:10）：结果不随测试运行时刻变化。
  testWidgets(
    '上课缺少目标时不从课程编号生成动作',
    (tester) =>
        withClock(Clock.fixed(DateTime.utc(2026, 10, 28, 0, 10)), () async {
          final slot = ResourceSlot<ReadResult<List<SigninClass>>>(
            staleTime: const Duration(minutes: 4),
            backing: ResourceBacking.memoryOnly,
          );
          addTearDown(slot.dispose);
          slot.seed(
            const ReadResult<List<SigninClass>>(
              resolvedRoute: ConnectionMode.direct,
              data: [
                SigninClass(
                  courseId: '课程不是上课目标',
                  courseName: '合成上课课',
                  classBeginTime: '08:00',
                  classEndTime: '09:40',
                  signStatus: 0,
                  signinEligibility: ActionEligibility.unknown,
                ),
              ],
            ),
            updatedAt: DateTime.utc(2026, 10, 28, 0, 10),
          );
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SigninPage(slot: slot, onRefresh: () async {}),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final button = find.widgetWithText(FilledButton, '上课');
          expect(button, findsOneWidget);
          expect(tester.widget<FilledButton>(button).onPressed, isNull);
        }),
  );

  testWidgets('SPOC 详情使用 typed assignmentId 打开对应动态槽位', (tester) async {
    final fetched = <String>[];
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is SpocDetailKey) {
          fetched.add(key.assignmentId);
          return ReadResult<SpocAssignmentDetail>(
            resolvedRoute: ConnectionMode.direct,
            data: SpocAssignmentDetail(
              assignmentId: key.assignmentId,
              courseId: 'c',
              courseName: '合成课程',
              title: '合成作业',
              submissionStatus: SpocSubmissionStatus.unsubmitted,
              submissionStatusText: '未提交',
              submitModes: const <String>[],
              allowedExtensions: const <String>[],
              isGroupAssignment: false,
            ),
          );
        }
        return null;
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    store.spocAssignments.seed(
      const ReadResult<SpocAssignments>(
        resolvedRoute: ConnectionMode.direct,
        data: SpocAssignments(
          termCode: '2026-2027-1',
          assignments: <SpocAssignmentSummary>[
            SpocAssignmentSummary(
              courseId: 'c',
              courseName: '合成课程',
              assignmentId: 'a',
              title: '合成作业',
              submissionStatus: SpocSubmissionStatus.unsubmitted,
              submissionStatusText: '未提交',
            ),
          ],
        ),
      ),
      updatedAt: DateTime.now(),
    );
    await showTypedFeature(tester, FeatureId.spoc, store);
    await tester.tap(find.byType(AssignmentCard));
    await tester.pumpAndSettle();
    expect(fetched, ['a']);
  });

  testWidgets('希冀详情展示题目明细且支持按课程与作业编号加载', (tester) async {
    const key = JudgeDetailKey(courseId: 'B', assignmentId: 'same');
    final store = ResourceStore(client: FakeBridgeSessionClient());
    addTearDown(store.dispose);
    store
        .dynamicSlot<ReadResult<JudgeAssignmentDetail>>(key)
        .seed(
          const ReadResult<JudgeAssignmentDetail>(
            resolvedRoute: ConnectionMode.direct,
            data: JudgeAssignmentDetail(
              courseId: 'B',
              courseName: 'B 课程',
              assignmentId: 'same',
              title: 'B 作业',
              totalProblems: 1,
              submittedCount: 0,
              submissionStatus: JudgeSubmissionStatus.unsubmitted,
              submissionStatusText: '未提交',
              problems: <JudgeProblem>[
                JudgeProblem(
                  name: 'B 的题目',
                  status: JudgeSubmissionStatus.unsubmitted,
                  statusText: '未提交',
                ),
              ],
            ),
          ),
          updatedAt: DateTime.now(),
        );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: JudgeDetailPage(
            store: store,
            cacheEpoch: 0,
            courseId: 'B',
            assignmentId: 'same',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('B 作业'), findsOneWidget);
    expect(find.text('B 的题目'), findsOneWidget);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('SPOC 超长作业内容在下拉刷新容器内可正常上下滑动：$platform', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final longBody = List.generate(
        80,
        (i) => '第 ${i + 1} 段作业说明：请按实验指导书完成全部测试并附运行截图与分析总结。',
      ).join('\n\n');
      const key = SpocDetailKey('long-1');
      final detail = ReadResult<SpocAssignmentDetail>(
        resolvedRoute: ConnectionMode.direct,
        data: SpocAssignmentDetail(
          courseId: 'c1',
          courseName: '计算机网络',
          assignmentId: 'long-1',
          title: '超长作业标题',
          submissionStatus: SpocSubmissionStatus.unsubmitted,
          submissionStatusText: '未提交',
          contentPlainText: longBody,
          submitModes: const <String>[],
          allowedExtensions: const <String>[],
          isGroupAssignment: false,
        ),
      );
      var refreshes = 0;
      final client = FakeBridgeSessionClient()
        ..onFetchDynamicSlot = (requested, force, _) async {
          if (requested == key && force) refreshes++;
          return detail;
        };
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      store
          .dynamicSlot<ReadResult<SpocAssignmentDetail>>(key)
          .seed(detail, updatedAt: DateTime.now());
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Scaffold(
            body: SpocDetailPage(
              store: store,
              cacheEpoch: 0,
              assignmentId: 'long-1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final listFinder = find.byType(ListView);
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(of: listFinder, matching: find.byType(Scrollable))
                .first,
          )
          .position;
      expect(position.maxScrollExtent, greaterThan(1000));
      expect(position.pixels, 0);

      // 起点落在“作业内容”正文区域内向上滑，页面应流畅下滚。
      await tester.dragFrom(const Offset(195, 650), const Offset(0, -450));
      await tester.pumpAndSettle();
      final afterDown = position.pixels;
      expect(afterDown, greaterThan(300));

      // 继续从屏幕中部正文区域向上滑，确认进入纯文本占满屏幕后仍可滑动。
      await tester.dragFrom(const Offset(195, 500), const Offset(0, -450));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(afterDown + 300));

      // 在纯文本占满屏幕时向下滑回顶部，不应卡死。
      final deepOffset = position.pixels;
      await tester.dragFrom(const Offset(195, 300), const Offset(0, 450));
      await tester.pumpAndSettle();
      expect(position.pixels, lessThan(deepOffset - 300));

      // 回到顶部后，在正文区域下拉仍可触发刷新，且长按正文仍可选择复制。
      position.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.dragFrom(const Offset(195, 650), const Offset(0, 330));
      await tester.pumpAndSettle();
      expect(refreshes, 1);

      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.longPressAt(const Offset(195, 650));
      await tester.pumpAndSettle();
      Actions.invoke(
        tester.element(find.text(longBody)),
        CopySelectionTextIntent.copy,
      );
      await tester.pump();
      expect(copied, isNotNull);
      expect(copied, isNotEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}

Future<void> showTypedFeature(
  WidgetTester tester,
  FeatureId feature,
  ResourceStore store, {
  Size size = const Size(800, 1200),
  double textScale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: ShellFixture(
        user: const UserSummary(username: 'fixture'),
        store: store,
        initialDestination: UiDestination.forFeature(feature),
        snapshots: resolvedHomeSnapshots(),
      ).build(),
    ),
  );
  await tester.pumpAndSettle();
  final card = find.descendant(
    of: find.byType(CustomScrollView),
    matching: find.widgetWithText(Card, feature.title),
  );
  await tester.ensureVisible(card);
  await tester.pumpAndSettle();
  await tester.tap(card);
  await tester.pumpAndSettle();
}
