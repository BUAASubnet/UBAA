import 'package:flutter/material.dart' show FilterChip;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/coursework/assignment_content.dart'
    show AssignmentCard;
import 'package:ubaa_app/src/ui/features/coursework/assignment_filters.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'content_test.dart' show showTypedFeature;

SpocAssignmentSummary spoc(
  String title,
  SpocSubmissionStatus status,
  String? due, {
  String? start,
}) => SpocAssignmentSummary(
  courseId: 'c',
  courseName: 'Synthetic 课程',
  assignmentId: title,
  title: title,
  submissionStatus: status,
  submissionStatusText: status.name,
  startTime: start,
  dueTime: due,
);

void main() {
  test('SPOC 未提交条件严格匹配，未知日期和截止边界沿旧版', () {
    const defaults = AssignmentListFilters(isSpoc: true);
    final now = DateTime(2026, 10, 23, 12);
    final source = [
      spoc(
        '未提交',
        SpocSubmissionStatus.unsubmitted,
        '2026-10-23 12:00:00',
        start: '2026-10-21 12:00:00',
      ),
      spoc(
        '已提交',
        SpocSubmissionStatus.submitted,
        null,
        start: '2026-10-22 12:00:00',
      ),
      spoc(
        '未知状态',
        SpocSubmissionStatus.unknown,
        '无法解析',
        start: '2026-10-20 12:00:00',
      ),
      spoc('刚截止', SpocSubmissionStatus.unsubmitted, '2026-10-23 11:59:59'),
    ];
    List<String> titles(AssignmentListFilters filters) =>
        filters.applySpoc(source, '', now: now).map((d) => d.title).toList();
    expect(titles(defaults), ['未提交']);
    final allStatuses = defaults.copyWith(onlyUnfinished: false);
    expect(titles(allStatuses), containsAll(['未提交', '已提交', '未知状态']));
    expect(titles(allStatuses), isNot(contains('刚截止')));
    final unsubmitted = defaults.copyWith(onlyUnfinished: true);
    expect(titles(unsubmitted), ['未提交']);
    final both = unsubmitted.copyWith(showExpired: true);
    expect(titles(both), ['刚截止', '未提交']);
    expect(titles(both.copyWith(showExpired: false)), ['未提交']);
    expect(titles(allStatuses.copyWith(byStart: true)).first, '未知状态');
    expect(
      titles(allStatuses.copyWith(ascending: false)),
      titles(allStatuses).reversed.toList(),
    );
  });

  testWidgets('SPOC 默认仅显示未提交，关闭条件可见已提交且筛选零读取', (tester) async {
    final detailReads = <String>[];
    var listReads = 0;
    final client = FakeBridgeSessionClient()
      ..onFetchCoreSlot = (id, _, _) async {
        if (id == CoreSlotId.spocAssignments) listReads++;
        return null;
      }
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is SpocDetailKey) {
          detailReads.add(key.assignmentId);
          return ReadResult<SpocAssignmentDetail>(
            resolvedRoute: ConnectionMode.direct,
            data: SpocAssignmentDetail(
              assignmentId: key.assignmentId,
              courseId: 'c',
              courseName: 'Synthetic 课程',
              title: key.assignmentId,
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
      ReadResult<SpocAssignments>(
        resolvedRoute: ConnectionMode.direct,
        data: SpocAssignments(
          termCode: '2026-2027-1',
          assignments: [
            spoc(
              '当前未提交',
              SpocSubmissionStatus.unsubmitted,
              '2099-02-01 00:00:00',
            ),
            spoc(
              '当前已提交',
              SpocSubmissionStatus.submitted,
              '2099-01-01 00:00:00',
            ),
            spoc(
              '历史未提交',
              SpocSubmissionStatus.unsubmitted,
              '2000-01-01 00:00:00',
            ),
            spoc(
              '历史已提交',
              SpocSubmissionStatus.submitted,
              '2000-01-01 00:00:00',
            ),
          ],
        ),
      ),
      updatedAt: DateTime.now(),
    );
    await showTypedFeature(tester, FeatureId.spoc, store);
    expect(find.text('历史未提交'), findsNothing);
    expect(find.text('当前已提交'), findsNothing);
    expect(find.text('当前未提交'), findsOneWidget);
    await openQueryPanel(tester);
    final unfinished = find.widgetWithText(FilterChip, '仅显示未提交');
    expect(tester.widget<FilterChip>(unfinished).selected, isTrue);
    expect(find.text('加载历史作业'), findsNothing);
    await tester.tap(unfinished);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(unfinished).selected, isFalse);
    await closeQueryPanel(tester);
    expect(find.text('当前已提交'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('当前已提交')).dy,
      lessThan(tester.getTopLeft(find.text('当前未提交')).dy),
    );
    await openQueryPanel(tester);
    await tester.tap(find.text('仅显示未提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('显示已截止'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, '显示已截止'))
          .selected,
      isTrue,
    );
    await closeQueryPanel(tester);
    expect(find.text('历史未提交'), findsOneWidget);
    expect(find.text('历史已提交'), findsNothing);
    expect(find.text('当前已提交'), findsNothing);
    await openQueryPanel(tester);
    await tester.tap(find.text('降序'));
    await closeQueryPanel(tester);
    await tester.enterText(searchField, '  SYNTHETIC ');
    await tester.pumpAndSettle();
    expect(find.text('当前未提交'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('当前未提交')).dy,
      lessThan(tester.getTopLeft(find.text('历史未提交')).dy),
    );
    expect(listReads, 0);
    expect(detailReads, isEmpty);
    await tester.tap(find.byType(AssignmentCard).first);
    await tester.pumpAndSettle();
    expect(detailReads, ['当前未提交']);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('历史未提交'), findsOneWidget);
    expect(find.text('历史已提交'), findsNothing);
    expect(listReads, 0);
    expect(detailReads, hasLength(1));
  });

  testWidgets('SPOC 默认筛选隐藏全部作业时展示空态并支持一键显示全部作业', (tester) async {
    final store = ResourceStore(client: FakeBridgeSessionClient());
    addTearDown(store.dispose);
    store.spocAssignments.seed(
      ReadResult<SpocAssignments>(
        resolvedRoute: ConnectionMode.direct,
        data: SpocAssignments(
          termCode: '2026-2027-1',
          assignments: [
            spoc('已交作业', SpocSubmissionStatus.submitted, '2099-01-01 00:00:00'),
          ],
        ),
      ),
      updatedAt: DateTime.now(),
    );
    await showTypedFeature(tester, FeatureId.spoc, store);
    expect(find.text('当前筛选下没有 SPOC 作业'), findsOneWidget);
    await tester.tap(find.text('显示全部作业'));
    await tester.pumpAndSettle();
    expect(find.text('已交作业'), findsOneWidget);
  });
}
