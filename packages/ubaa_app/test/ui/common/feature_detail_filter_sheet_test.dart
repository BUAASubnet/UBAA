import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/common/feature_detail.dart';
import 'package:ubaa_app/src/ui/common/filters/feature_filters.dart';
import 'package:ubaa_app/src/ui/features/coursework/assignment_filters.dart';
import 'package:ubaa_app/src/ui/theme.dart';

class _TestFilterDetailView extends FeatureDetailView {
  const _TestFilterDetailView({
    required super.snapshot,
    super.feature = FeatureId.spoc,
    required super.onBack,
    required super.onRetry,
    super.key,
  });

  @override
  State<FeatureDetailView> createState() => _TestFilterDetailViewState();
}

class _TestFilterDetailViewState extends FeatureDetailViewState {
  AssignmentListFilters filters = const AssignmentListFilters(isSpoc: true);

  @override
  FeatureFilterControls? get filterControls => FeatureFilterControls(
    kind: FeatureFilterKind.assignments,
    feature: widget.feature,
    query: widget.query ?? const FeatureQuery(),
    details: widget.snapshot.details,
    assignmentFilters: filters,
    onAssignmentFiltersChanged: (next) => setState(() => filters = next),
    onLoadAssignmentHistory: () {},
  );
}

void main() {
  testWidgets('子类 setState 切换条件时已打开的筛选面板同步刷新', (tester) async {
    final key = GlobalKey<_TestFilterDetailViewState>();
    const snapshot = FeatureSnapshot(
      feature: FeatureId.spoc,
      status: FeatureLoadStatus.success,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: _TestFilterDetailView(
            key: key,
            snapshot: snapshot,
            onBack: () {},
            onRetry: () async {},
          ),
        ),
      ),
    );

    key.currentState!.togglePanel();
    await tester.pumpAndSettle();

    final unfinishedChipFinder = find.widgetWithText(FilterChip, '仅显示未提交');
    expect(tester.widget<FilterChip>(unfinishedChipFinder).selected, isTrue);
    expect(find.text('加载历史作业'), findsNothing);

    await tester.tap(find.text('仅显示未提交'));
    await tester.pumpAndSettle();
    expect(key.currentState!.filters.onlyUnfinished, isFalse);
    expect(tester.widget<FilterChip>(unfinishedChipFinder).selected, isFalse);

    await tester.tap(find.text('显示已截止'));
    await tester.pumpAndSettle();
    expect(key.currentState!.filters.showExpired, isTrue);
    expect(find.text('加载历史作业'), findsOneWidget);
  });
}
