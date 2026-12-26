import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart' show ResourceStore, YgdkRecordsKey;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import '../write_harness.dart';

ResourceStore fixtureYgdkStore() {
  final store = ResourceStore();
  addTearDown(store.dispose);
  final now = DateTime.now();
  store.ygdk.seed(
    const ReadResult<YgdkOverview>(
      resolvedRoute: ConnectionMode.direct,
      data: YgdkOverview(
        complete: true,
        retainedCounts: false,
        summary: YgdkTermSummary(termCount: 0, termCountUnobserved: false),
        classifyId: 31,
        classifyName: '体育',
        defaultItemId: 7,
        defaultItemName: '跑步项目',
        items: <YgdkItem>[
          YgdkItem(
            itemId: 7,
            name: '跑步项目',
            submitEligibility: ActionEligibility.allowed,
            submitTarget: YgdkSubmitTarget(classifyId: 31, itemId: 7),
          ),
        ],
      ),
    ),
    updatedAt: now,
  );
  store
      .dynamicSlot<ReadResult<YgdkRecordsPage>>(const YgdkRecordsKey())
      .seed(
        const ReadResult<YgdkRecordsPage>(
          resolvedRoute: ConnectionMode.direct,
          data: YgdkRecordsPage(
            content: <YgdkRecord>[],
            total: 0,
            page: 1,
            size: 20,
            hasMore: false,
          ),
          pagination: PageInfo(page: 1, size: 20, total: 0, hasMore: false),
        ),
        updatedAt: now,
      );
  return store;
}

Map<FeatureId, FeatureSnapshot> fixtureYgdkSnapshots() =>
    <FeatureId, FeatureSnapshot>{
      for (final feature in FeatureId.values)
        feature: FeatureSnapshot(
          feature: feature,
          status: FeatureLoadStatus.success,
          summary: '已加载',
        ),
    };

Future<YgdkPhotoInput> fixtureValidYgdkPhoto() async => YgdkPhotoInput(
  bytes: base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
    'AAAADUlEQVQIHWP4z8DwHwAFgAI/ScLZYQAAAABJRU5ErkJggg==',
  ),
  fileName: 'photo.png',
  mimeType: 'image/png',
);

Future<void> fixturePumpYgdkShell(
  WidgetTester tester, {
  required Key key,
  ResourceStore? store,
  YgdkSubmitExecutor? submit,
  YgdkPhotoPicker? picker,
  YgdkPhotoPicker? camera,
  Future<void> Function(WriteOperation)? onWriteCompleted,
}) => tester.pumpWidget(
  MaterialApp(
    theme: UbaaTheme.light(),
    home: coordinatedShell(
      key: key,
      user: const UserSummary(username: 'student'),
      store: store ?? fixtureYgdkStore(),
      snapshots: fixtureYgdkSnapshots(),
      onRefresh: () async {},
      onRetryFeature: (_) async {},
      onSubmitYgdk: submit,
      onPickYgdkPhoto: picker,
      onCaptureYgdkPhoto: camera,
      onWriteCompleted: onWriteCompleted,
      onLogout: () async {},
      onLogoutAndClearAccount: () async {},
    ),
  ),
);

Future<void> fixtureOpenYgdkDetails(WidgetTester tester) async {
  await tester.tap(find.byIcon(UiDestination.campus.icon));
  await tester.pumpAndSettle();
  await openFeature(tester, FeatureId.ygdk);
  await tester.pumpAndSettle();
}

Future<void> fixtureOpenAndFillYgdkForm(WidgetTester tester) async {
  await fixtureOpenYgdkDetails(tester);
  await tester.tap(find.byTooltip('新增打卡'));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.widgetWithText(TextField, '开始时间'),
    '2026-09-01 08:00',
  );
  await tester.enterText(
    find.widgetWithText(TextField, '结束时间'),
    '2026-09-01 09:00',
  );
  await tester.ensureVisible(find.text('选择照片'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('选择照片'));
  await tester.pumpAndSettle();
}
