import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/app/home.dart';
import 'package:ubaa_ui/src/common/error_card.dart';
import 'package:ubaa_ui/src/features/course_hub/entries.dart';
import 'package:ubaa_ui/src/shared/tab_navigation.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

void main() {
  testWidgets('CourseHubEntries.wrap 使用稳定回调时，相同快照不重复通知依赖子树', (tester) async {
    const snap = CourseHubSnapshot(
      termCode: '2026-fall',
      courses: [
        CourseHubCourse(
          key: 'k1',
          name: '合成课',
          courseCode: 'C1',
          credit: null,
          teachers: [],
          slots: [],
          nextClass: null,
          spocCourses: [],
          judgeLinks: [],
          assignments: [],
          exams: [],
          grades: [],
        ),
      ],
    );
    final source = ValueNotifier<CourseHubSnapshot>(snap);
    addTearDown(source.dispose);
    var dependentBuilds = 0;
    final opened = <String>[];
    void handleOpen(String key) => opened.add(key);

    final child = Builder(
      builder: (context) {
        dependentBuilds++;
        final entries = CourseHubEntries.of(context);
        return TextButton(
          onPressed: entries?.course('k1'),
          child: const Text('打开'),
        );
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CourseHubEntries.wrap(source, '2026-fall', child, handleOpen),
        ),
      ),
    );
    expect(dependentBuilds, 1);

    // 用新实例但同值重建 wrap，不应触发 updateShouldNotify
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CourseHubEntries.wrap(source, '2026-fall', child, handleOpen),
        ),
      ),
    );
    expect(dependentBuilds, 1, reason: 'open 回调稳定且快照未变，不应通知依赖者');

    await tester.tap(find.text('打开'));
    expect(opened, ['k1']);
  });

  testWidgets('uiShowDiagnosticsDialog 不对调用方 BuildContext 注册依赖', (
    tester,
  ) async {
    var builderBuilds = 0;
    String label = '标签A';
    BuildContext? captured;
    final scaffold = Scaffold(
      body: Builder(
        builder: (context) {
          builderBuilds++;
          captured = context;
          return const SizedBox.shrink();
        },
      ),
    );

    Future<void> mount() => tester.pumpWidget(
      MaterialApp(
        home: UiDiagnosticsScope(
          exportLabel: label,
          exportReport: (_) async => null,
          child: scaffold,
        ),
      ),
    );

    await mount();
    expect(builderBuilds, 1);
    final future = uiShowDiagnosticsDialog(captured!, () => '{}');
    await tester.pumpAndSettle();

    label = '标签B';
    await mount();
    expect(
      builderBuilds,
      1,
      reason: '调用 uiShowDiagnosticsDialog 不应让原上下文依赖 scope',
    );

    Navigator.of(captured!).pop();
    await tester.pumpAndSettle();
    await future;
  });

  testWidgets('CompactNavigationBar 仅依赖 padding，不因 viewInsets 变化而重建', (
    tester,
  ) async {
    const navBar = CompactNavigationBar(child: SizedBox(height: 56));
    Future<void> mount(EdgeInsets viewInsets) => tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            padding: const EdgeInsets.only(bottom: 16),
            viewInsets: viewInsets,
          ),
          child: const Scaffold(bottomNavigationBar: navBar),
        ),
      ),
    );

    await mount(EdgeInsets.zero);
    final box1 = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byType(CompactNavigationBar),
        matching: find.byType(DecoratedBox),
      ),
    );
    await mount(const EdgeInsets.only(bottom: 260));
    final box2 = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byType(CompactNavigationBar),
        matching: find.byType(DecoratedBox),
      ),
    );
    expect(
      identical(box1, box2),
      isTrue,
      reason: 'viewInsets 变化不应重建 CompactNavigationBar',
    );
  });

  testWidgets('HomeView 同快照重建不重复触发 onObserveProgress', (tester) async {
    var observed = 0;
    const week = WeekPresentation(
      requestTerm: 't1',
      responseTerm: 't1',
      number: 1,
      current: true,
      startDate: '2026-10-19',
      endDate: '2026-10-25',
    );
    const overview = YgdkOverview(
      termCount: 1,
      classifyId: 1,
      classifyName: '阳光跑',
      defaultItemId: 1,
      defaultItemName: '阳光跑',
      termTarget: 10,
    );
    final state = HomeState(
      now: DateTime(2026, 10, 20),
      projected: true,
      busy: false,
      offline: false,
      schedule: const HomeScheduleState(
        date: '2026-10-20',
        tomorrow: false,
        snapshot: FeatureSnapshot(feature: FeatureId.schedule),
      ),
      week: const FeatureResult.success(
        details: [FeatureDetail(title: '第1周', presentation: week)],
      ),
      sources: const {
        FeatureId.ygdk: FeatureSnapshot(
          feature: FeatureId.ygdk,
          status: FeatureLoadStatus.success,
          overview: overview,
        ),
      },
      todos: const [],
    );

    void handleObserve(WeekPresentation _, YgdkOverview _) => observed++;
    void handleFeatureTap(FeatureId _) {}
    Future<void> handleRetryFeature(FeatureId _) async {}
    Future<void> handleRefresh() async {}
    void handleTodoTap(HomeTodo _) {}

    Future<void> mount(int tick) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeView(
            key: const ValueKey('home'),
            state: state,
            visible: true,
            recentFeatures: tick == 0 ? const [] : const [FeatureId.grades],
            onFeatureTap: handleFeatureTap,
            onRetryFeature: handleRetryFeature,
            onRefresh: handleRefresh,
            onTodoTap: handleTodoTap,
            onObserveProgress: handleObserve,
          ),
        ),
      ),
    );

    await mount(0);
    await tester.pump();
    expect(observed, 1);

    await mount(1);
    await tester.pump();
    expect(observed, 1, reason: 'week 与 overview 未变时不应重复触发 onObserveProgress');
  });
}
