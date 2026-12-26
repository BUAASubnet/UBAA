import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show MemoryCgyyReservationDefaultsStore;
import 'package:ubaa_app/src/ui/features/assistant/chat_business.dart';
import 'package:ubaa_app/src/ui/write/cgyy/draft.dart';
import 'package:ubaa_app/src/ui/write/cgyy/form.dart';

const target = CgyyReserveAction(
  venueSiteId: 7,
  reservationDate: '2026-10-28',
  spaceId: 4,
  timeId: 9,
  timeOrdinal: 0,
  venueSpaceGroupId: null,
  eligibility: ActionEligibility.allowed,
);
const defaults = CgyyReservationDefaults(
  phone: 'synthetic-phone',
  theme: '合成主题',
  purposeType: 37,
  joinerNum: '3',
  activityContent: '讨论',
  joiners: '合成人员',
);
const purposes = ReadResult<CgyyPurposeTypes>(
  data: CgyyPurposeTypes(
    items: <CgyyPurposeType>[CgyyPurposeType(key: 37, name: '合成用途')],
    source: CgyyPurposeSource.upstream,
  ),
);

void main() {
  testWidgets('助手只借用账号偏好，回传编辑后的表单并保留原动作', (tester) async {
    final store = MemoryCgyyReservationDefaultsStore();
    await store.write('a', defaults);
    var writes = 0;
    final result = await openChatForm(
      tester,
      loadDefaults: () => store.read('a'),
      saveDefaults: (value) => store.write('a', value),
    );
    final theme = find.widgetWithText(TextField, '预约主题');
    expect(tester.widget<TextField>(theme).controller!.text, defaults.theme);
    await tester.enterText(theme, '新的讨论主题');
    await tester.tap(find.text('提交预约'));
    await tester.pumpAndSettle();
    expect(writes, 0);
    final saved = await store.read('a');
    expect(saved?.theme, '新的讨论主题');
    expect(await store.read('b'), isNull);
    expect(result.input()?.theme, saved?.theme);
    expect(result.input()?.phone, defaults.phone);
    expect(result.input()?.actions.single, same(target));
  });
  testWidgets('账号换代时关闭助手表单，丢弃迟到的上个账号偏好', (tester) async {
    final pending = Completer<CgyyReservationDefaults?>();
    final saved = <CgyyReservationDefaults>[];
    final result = await openChatForm(
      tester,
      loadDefaults: () => pending.future,
      saveDefaults: (v) async => saved.add(v),
    );
    result.generation.value++;
    await tester.pumpAndSettle();
    pending.complete(defaults);
    await tester.pumpAndSettle();
    expect(find.text('填写预约信息'), findsNothing);
    expect(find.text(defaults.phone), findsNothing);
    expect(result.input(), isNull);
    expect(saved, isEmpty);
  });

  for (final edited in [false, true]) {
    testWidgets('上次内容可直接编辑，校验通过后保存当前输入：编辑=$edited', (tester) async {
      CgyySubmitInput? result;
      final saved = <CgyyReservationDefaults>[];
      await open(tester, defaults, saved, (v) => result = v);
      final phone = find.widgetWithText(TextField, '联系电话');
      for (final entry in {
        '联系电话': defaults.phone,
        '预约主题': defaults.theme,
        '参与人数': defaults.joinerNum,
        '活动内容': defaults.activityContent,
        '参与人说明': defaults.joiners,
      }.entries) {
        final field = tester.widget<TextField>(
          find.widgetWithText(TextField, entry.key),
        );
        expect(field.controller!.text, entry.value);
        expect(field.decoration!.hintText, isNull);
      }
      if (edited) await tester.enterText(phone, 'new-synthetic-phone');
      expect(saved, isEmpty);
      await tester.tap(find.text('提交预约'));
      await tester.pumpAndSettle();
      expect(result?.phone, edited ? 'new-synthetic-phone' : defaults.phone);
      expect(result?.purposeType, 37);
      expect(result?.joinerNum, 3);
      expect(result?.theme, defaults.theme);
      expect(result?.activityContent, defaults.activityContent);
      expect(result?.joiners, defaults.joiners);
      expect(saved.single.phone, result?.phone);
    });
  }
  testWidgets('清空预填内容只提示必填，不能暗中提交上次的值', (tester) async {
    final saved = <CgyyReservationDefaults>[];
    await open(tester, defaults, saved, (_) => fail('清空的内容不能自动恢复'));
    final theme = find.widgetWithText(TextField, '预约主题');
    await tester.enterText(theme, '');
    await tester.tap(find.text('提交预约'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(theme).decoration!.errorText, '请填写预约主题');
    expect(saved, isEmpty);
  });
  testWidgets('偏好迟到时只补未编辑项，包括保留主动清空的人数', (tester) async {
    final loading = Completer<CgyyReservationDefaults?>();
    await open(tester, null, [], (_) {}, loadDefaults: () => loading.future);
    final phone = find.widgetWithText(TextField, '联系电话');
    final count = find.widgetWithText(TextField, '参与人数');
    expect(tester.widget<TextField>(count).controller!.text, '1');
    await tester.enterText(phone, '新内容');
    await tester.ensureVisible(count);
    await tester.enterText(count, '');
    loading.complete(defaults);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(phone).controller!.text, '新内容');
    expect(tester.widget<TextField>(count).controller!.text, isEmpty);
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, '预约主题'))
          .controller!
          .text,
      defaults.theme,
    );
  });
  testWidgets('用途不可用时标记活动类型且不保存或提交', (tester) async {
    final saved = <CgyyReservationDefaults>[];
    await open(
      tester,
      defaults,
      saved,
      (_) => fail('用途缺失不得提交'),
      purposesAvailable: false,
    );
    await tester.tap(find.text('提交预约'));
    await tester.pumpAndSettle();
    final field = find.byWidgetPredicate(
      (w) => w is InputDecorator && w.decoration.labelText == '活动类型',
    );
    expect(
      tester.widget<InputDecorator>(field).decoration.errorText,
      '请选择活动类型',
    );
    expect(saved, isEmpty);
  });
  testWidgets('逐项标记缺失字段，填好一项后消除该项错误且不保存无效表单', (tester) async {
    final saved = <CgyyReservationDefaults>[];
    await open(tester, null, saved, (_) => fail('无效表单不得提交'));
    await tester.tap(find.text('提交预约'));
    await tester.pumpAndSettle();
    for (final label in ['联系电话', '预约主题', '活动内容', '参与人说明']) {
      final field = find.widgetWithText(TextField, label);
      await tester.ensureVisible(field);
      expect(
        tester.widget<TextField>(field).decoration!.errorText,
        '请填写$label',
      );
      await tester.enterText(field, '合成内容');
      await tester.pump();
      expect(tester.widget<TextField>(field).decoration!.errorText, isNull);
    }
    final people = find.widgetWithText(TextField, '参与人数');
    await tester.ensureVisible(people);
    await tester.enterText(people, '0');
    await tester.pump();
    expect(tester.widget<TextField>(people).decoration!.errorText, '请填写正整数');
    await tester.tap(find.text('提交预约'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
  });
}

Future<void> open(
  WidgetTester tester,
  CgyyReservationDefaults? value,
  List<CgyyReservationDefaults> saved,
  void Function(CgyySubmitInput?) done, {
  bool purposesAvailable = true,
  Future<CgyyReservationDefaults?> Function()? loadDefaults,
}) async {
  final draft = CgyyFormDraft();
  addTearDown(draft.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => done(
              await uiCollectCgyyReservation(
                context,
                target,
                [target],
                formContext: CgyyFormContext(
                  draft: draft,
                  loadDefaults: loadDefaults ?? () async => value,
                  saveDefaults: (v) async => saved.add(v),
                  loadPurposes: (_) async => purposesAvailable
                      ? purposes
                      : const ReadResult<CgyyPurposeTypes>(
                          data: CgyyPurposeTypes(
                            items: <CgyyPurposeType>[],
                            source: CgyyPurposeSource.upstream,
                          ),
                        ),
                ),
              ),
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}

Future<({ValueNotifier<int> generation, CgyySubmitInput? Function() input})>
openChatForm(
  WidgetTester tester, {
  Future<CgyyReservationDefaults?> Function()? loadDefaults,
  Future<void> Function(CgyyReservationDefaults)? saveDefaults,
}) async {
  final generation = ValueNotifier(0);
  addTearDown(generation.dispose);
  CgyySubmitInput? result;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final ui = businessInteraction(
                context,
                generation,
                () => true,
                loadCgyyDefaults: loadDefaults,
                saveCgyyDefaults: saveDefaults,
              );
              result = await ui.venue!((
                actions: const [target],
                label: '研讨室时段',
                route: ConnectionMode.direct,
                purposes: (_) async => purposes,
              ));
            },
            child: const Text('打开预约表单'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开预约表单'));
  await tester.pumpAndSettle();
  expect(find.text('填写预约信息'), findsOneWidget);
  return (generation: generation, input: () => result);
}
