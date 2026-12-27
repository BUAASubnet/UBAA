import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/exam/page.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  testWidgets('选项打开后清理业务内容不能应用旧学期', (tester) async {
    final epoch = ValueNotifier(0);
    addTearDown(epoch.dispose);
    final client = FakeBridgeSessionClient();
    await _show(
      tester,
      client,
      (_) async => const ReadResult<List<Term>>(
        data: [
          Term(
            itemCode: 'old-term',
            itemName: '旧会话学期',
            selected: false,
            itemIndex: 1,
          ),
        ],
      ),
      epoch: epoch,
    );
    await tester.tap(find.text('当前学期'));
    await tester.pumpAndSettle();
    epoch.value++;
    await tester.pumpAndSettle();
    await tester.tap(find.text('旧会话学期'));
    await tester.pumpAndSettle();
    expect(client.fetchedDynamicSlots, isEmpty);
    expect(find.text('网络已切换，请重新选择学期'), findsOneWidget);
  });

  testWidgets('考试学期按名称选择，只提交typed编码而非展示字段', (tester) async {
    final loads = <bool>[];
    final client = FakeBridgeSessionClient();
    await _show(tester, client, (force) async {
      loads.add(force);
      return const ReadResult<List<Term>>(
        data: [
          Term(
            itemCode: 'term-safe',
            itemName: '2026秋季学期',
            selected: true,
            itemIndex: 1,
          ),
        ],
      );
    });

    expect(loads, isEmpty);
    await tester.tap(find.text('当前学期'));
    await tester.pumpAndSettle();
    expect(loads, [false]);
    await tester.tap(find.text('2026秋季学期'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(client.fetchedDynamicSlots, [const ExamArrangementKey('term-safe')]);
  });

  testWidgets('学期选项失败可显式重试，且不提供手填学期编码', (tester) async {
    final loads = <bool>[];
    final client = FakeBridgeSessionClient();
    await _show(tester, client, (force) async {
      loads.add(force);
      throw const UiError(
        code: UbaaErrorCode.networkError,
        title: '读取失败',
        message: '暂时无法获取学期',
        retryable: true,
      );
    });
    await tester.tap(find.text('当前学期'));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法获取学期'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '重试'));
    await tester.pumpAndSettle();
    expect(loads, [false, true]);
    // 对话框形式只保留右上角关闭，不再重复“取消”。
    await tester.tap(find.byTooltip('关闭').last);
    await tester.pumpAndSettle();
    expect(find.text('学期编码'), findsNothing);
    expect(client.fetchedDynamicSlots, isEmpty);
    expect(tester.takeException(), isNull);
  });
}

/// 学期只在考试筛选中提供；成绩由页面顶部切换器负责。
Future<void> _show(
  WidgetTester tester,
  FakeBridgeSessionClient client,
  Future<ReadResult<List<Term>>> Function(bool) loader, {
  ValueNotifier<int>? epoch,
}) async {
  final revisions = epoch ?? ValueNotifier(0);
  if (epoch == null) addTearDown(revisions.dispose);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(800, 1000);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final store = ResourceStore(client: client);
  addTearDown(store.dispose);
  store.exams.seed(
    const ReadResult<ExamArrangement>(
      data: ExamArrangement(
        arranged: [Exam(courseName: '合成考试', examDate: '2999-10-01')],
        notArranged: [],
      ),
    ),
    updatedAt: DateTime.now(),
    stale: false,
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: ValueListenableBuilder<int>(
        valueListenable: revisions,
        builder: (_, revision, _) => Scaffold(
          body: ExamPage(store: store, cacheEpoch: revision, loadTerms: loader),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(
    find.byKey(const ValueKey<String>('resource-filter-button')),
  );
  await tester.pumpAndSettle();
}
