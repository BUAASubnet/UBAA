import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../assignments/content_test.dart' show showFeature;
import '../../support/navigation.dart';

void main() {
  testWidgets('不完整的空缓存不能显示成确定的暂无数据', (tester) async {
    await showFeature(
      tester,
      FeatureId.exam,
      [],
      [],
      status: FeatureLoadStatus.success,
      evidence: DataEvidence(
        accountId: 'synthetic',
        origin: DataOrigin.persisted,
        fetchedAt: DateTime(2026, 9, 1),
        complete: false,
        savedForOffline: true,
      ),
    );
    expect(find.text('暂时没有可显示的内容'), findsOneWidget);
    expect(find.textContaining('暂无'), findsNothing);
  });

  testWidgets('后台恢复中仍显示已保存考试内容和原时间', (tester) {
    return withClock(Clock.fixed(DateTime.utc(2026, 11, 30)), () async {
      await showFeature(
        tester,
        FeatureId.exam,
        const [
          FeatureDetail(
            title: '已保存考试',
            presentation: ExamPresentation(arranged: true, date: '2026-12-01'),
          ),
        ],
        [],
        status: FeatureLoadStatus.loading,
        evidence: DataEvidence(
          accountId: 'synthetic',
          origin: DataOrigin.persisted,
          fetchedAt: DateTime(2026, 9, 1),
          complete: true,
          savedForOffline: true,
        ),
      );
      expect(find.text('已保存考试'), findsWidgets);
    });
  });

  testWidgets('只有已结束考试时先说明暂无即将进行的考试', (tester) async {
    await showFeature(tester, FeatureId.exam, const [
      FeatureDetail(
        title: '已结束考试一',
        presentation: ExamPresentation(arranged: true, date: '2020-01-01'),
      ),
    ], []);
    expect(find.text('暂无即将进行的考试'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('暂无即将进行的考试')).dy,
      lessThan(tester.getTopLeft(find.text('已结束考试 (1)')).dy),
    );
  });

  testWidgets('考试跨本地20条分组，结束默认收起且未来先于待定', (tester) async {
    final queries = <FeatureQuery>[];
    await showFeature(tester, FeatureId.exam, [
      for (var i = 0; i < 24; i++)
        FeatureDetail(
          title: '已结束$i',
          presentation: const ExamPresentation(
            arranged: true,
            date: '2020-01-01',
          ),
        ),
      const FeatureDetail(
        title: '日期异常',
        presentation: ExamPresentation(
          arranged: true,
          date: '教务待确认',
          startTime: '午后',
        ),
      ),
      const FeatureDetail(
        title: '较晚考试',
        presentation: ExamPresentation(arranged: true, date: '2999-10-02'),
      ),
      const FeatureDetail(
        title: '较早考试',
        presentation: ExamPresentation(
          arranged: true,
          date: '2999-10-01',
          seat: 'A018',
          startTime: '09:00',
        ),
      ),
      const FeatureDetail(
        title: '未安排课程',
        presentation: ExamPresentation(arranged: false),
      ),
    ], queries);
    expect(find.text('已结束考试 (24)'), findsOneWidget);
    expect(find.text('已结束0'), findsNothing);
    expect(find.byType(DataTable), findsNothing);
    expect(find.text('座位 A018'), findsOneWidget);
    expect(find.text('09:00 开始'), findsOneWidget);
    expect(find.text('未安排'), findsOneWidget);
    expect(find.text('时间待定'), findsWidgets);
    expect(
      tester.getTopLeft(find.text('较早考试')).dy,
      lessThan(tester.getTopLeft(find.text('较晚考试')).dy),
    );
    expect(
      tester.getTopLeft(find.text('较晚考试')).dy,
      lessThan(tester.getTopLeft(find.text('日期异常')).dy),
    );
    expect(
      tester.getTopLeft(find.text('已结束考试 (24)')).dy,
      greaterThan(tester.getTopLeft(find.text('日期异常')).dy),
    );
    await tester.ensureVisible(find.text('已结束考试 (24)'));
    await tester.tap(find.text('已结束考试 (24)'));
    await tester.pumpAndSettle();
    expect(find.text('已结束0'), findsOneWidget);
    await openQueryPanel(tester);
    await closeQueryPanel(tester);
    expect(find.text('已结束0'), findsOneWidget);
    expect(queries, isEmpty);
    await tester.ensureVisible(find.text('日期异常'));
    await tester.tap(find.text('日期异常'));
    await tester.pumpAndSettle();
    expect(find.text('教务待确认 · 午后 开始'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('考试列表低频字段不占正文，本地详情保留完整日期和原字段', (tester) async {
    await showFeature(tester, FeatureId.exam, const [
      FeatureDetail(
        title: '合成考试',
        fields: [FeatureField(label: '原字段', value: '保留值')],
        presentation: ExamPresentation(
          arranged: true,
          date: '2999-10-01',
          startTime: '09:00',
          taskId: 'TASK-KEEP',
          type: '闭卷',
        ),
      ),
      FeatureDetail(
        title: '未安排课程',
        presentation: ExamPresentation(arranged: false),
      ),
    ], []);
    expect(find.text('未安排'), findsOneWidget);
    expect(find.text('TASK-KEEP'), findsNothing);
    expect(find.text('更多信息'), findsNothing);
    await tester.tap(find.text('合成考试'));
    await tester.pumpAndSettle();
    // 宽屏面板以对话框显示。
    expect(
      find.byWidgetPredicate((w) => w is BottomSheet || w is Dialog),
      findsOneWidget,
    );
    expect(find.text('2999-10-01 · 09:00 开始'), findsOneWidget);
    expect(find.text('TASK-KEEP'), findsNothing);
    expect(find.text('保留值'), findsOneWidget);
  });
  testWidgets('考试低频typed任务编号也可从顶栏筛选，收起后不丢条件', (tester) async {
    final queries = <FeatureQuery>[];
    await showFeature(tester, FeatureId.exam, const [
      FeatureDetail(
        title: '目标考试',
        presentation: ExamPresentation(
          arranged: true,
          taskId: 'TASK-ONLY',
          date: '2999-01-01',
        ),
      ),
      FeatureDetail(
        title: '其他考试',
        presentation: ExamPresentation(arranged: true, date: '2999-01-01'),
      ),
    ], queries);
    await openQueryPanel(tester);
    await tester.enterText(searchField, 'TASK-ONLY');
    await closeQueryPanel(tester);
    expect(find.text('目标考试'), findsOneWidget);
    expect(find.text('其他考试'), findsNothing);
    expect(queries, isEmpty);
  });

  testWidgets('上课已完成使用右侧状态图标，低频字段按需查看', (tester) async {
    await showFeature(tester, FeatureId.signin, const [
      FeatureDetail(
        title: '合成已上课课程',
        fields: [FeatureField(label: '原字段', value: '只在详情')],
        presentation: SigninPresentation(
          courseId: 'course',
          classBeginTime: '08:00',
          classEndTime: '09:40',
          signStatus: 1,
        ),
        actions: [
          SigninPerformAction(
            scheduleId: 'target',
            eligibility: ActionEligibility.denied,
          ),
        ],
      ),
    ], []);
    expect(find.text('已签到'), findsOneWidget);
    expect(find.byType(Chip), findsNothing);
    expect(find.text('更多信息'), findsNothing);
    final title = tester.getRect(find.text('合成已上课课程'));
    final icon = tester.getRect(find.text('已签到'));
    expect(icon.left, greaterThan(title.left));
    expect((icon.center.dy - title.center.dy).abs(), lessThan(60));
    await tester.tap(find.byTooltip('课程详情'));
    await tester.pumpAndSettle();
    expect(find.text('只在详情'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '上课'), findsNothing);
  });
}
