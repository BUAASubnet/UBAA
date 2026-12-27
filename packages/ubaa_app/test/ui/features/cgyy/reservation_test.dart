import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/write/cgyy/draft.dart';
import 'package:ubaa_app/src/ui/write/cgyy/form.dart';
import 'package:ubaa_app/ui.dart';
import '../../support/ui/cgyy_writes.dart'
    show fixtureCgyyTextField, fixtureFillCgyyForm;

const _cgyyUiFirstAction = CgyyReserveAction(
  venueSiteId: 3,
  reservationDate: '2026-09-03',
  spaceId: 4,
  timeId: 900,
  venueSpaceGroupId: 9,
  timeOrdinal: 0,
  eligibility: ActionEligibility.allowed,
);

const _cgyyUiSecondAction = CgyyReserveAction(
  venueSiteId: 3,
  reservationDate: '2026-09-03',
  spaceId: 4,
  timeId: 100,
  venueSpaceGroupId: 9,
  timeOrdinal: 1,
  eligibility: ActionEligibility.allowed,
);

const _cgyyUiThirdAction = CgyyReserveAction(
  venueSiteId: 3,
  reservationDate: '2026-09-03',
  spaceId: 4,
  timeId: 700,
  venueSpaceGroupId: 9,
  timeOrdinal: 2,
  eligibility: ActionEligibility.allowed,
);

const _purposes = ReadResult<CgyyPurposeTypes>(
  data: CgyyPurposeTypes(
    items: <CgyyPurposeType>[CgyyPurposeType(key: 2, name: '合成用途')],
    source: CgyyPurposeSource.upstream,
  ),
);

void _registerCgyyReservationWriteTests() {
  testWidgets('研讨室表单底部按钮不被上一操作的SnackBar遮挡', (tester) async {
    await _pumpFormLauncher(
      tester,
      target: _cgyyUiFirstAction,
      available: const [_cgyyUiFirstAction],
      onSubmit: (_) async {},
    );
    await tester.tap(find.text('打开预约表单'));
    await tester.pumpAndSettle();
    final button = find.widgetWithText(FilledButton, '提交预约');
    ScaffoldMessenger.of(tester.element(button)).showSnackBar(
      const SnackBar(content: Text('上一操作结果'), duration: Duration(minutes: 1)),
    );
    await tester.pumpAndSettle();
    expect(button.hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('研讨室预约在 action 缺失、denied 或 unknown 时默认拒绝', () {
    const day = CgyyDayInfo(
      venueSiteId: 3,
      reservationDate: '2026-09-03',
      availableDates: ['2026-09-03'],
      timeSlots: [
        CgyyTimeSlot(
          id: 900,
          beginTime: '08:00',
          endTime: '09:00',
          label: '上午',
        ),
        CgyyTimeSlot(
          id: 901,
          beginTime: '09:00',
          endTime: '10:00',
          label: '上午',
        ),
        CgyyTimeSlot(
          id: 902,
          beginTime: '10:00',
          endTime: '11:00',
          label: '上午',
        ),
      ],
      spaces: [
        CgyySpaceAvailability(
          spaceId: 4,
          spaceName: '合成室',
          venueSiteId: 3,
          venueSpaceGroupId: 9,
          slots: [
            CgyySlotStatus(
              timeId: 900,
              reservationStatus: 1,
              reservationEligibility: ActionEligibility.allowed,
              reservationTarget: null,
            ),
            CgyySlotStatus(
              timeId: 901,
              reservationStatus: 1,
              reservationEligibility: ActionEligibility.denied,
              reservationTarget: CgyyReservationTarget(
                venueSiteId: 3,
                reservationDate: '2026-09-03',
                spaceId: 4,
                timeId: 901,
                venueSpaceGroupId: 9,
                timeOrdinal: 1,
              ),
            ),
            CgyySlotStatus(
              timeId: 902,
              reservationStatus: 1,
              reservationEligibility: ActionEligibility.unknown,
              reservationTarget: CgyyReservationTarget(
                venueSiteId: 3,
                reservationDate: '2026-09-03',
                spaceId: 4,
                timeId: 902,
                venueSpaceGroupId: 9,
                timeOrdinal: 2,
              ),
            ),
          ],
        ),
      ],
    );
    expect(day.eligibleActions(writesEnabled: true), isEmpty);
    expect(day.eligibleActions(writesEnabled: false), isEmpty);
  });

  testWidgets('场馆候选只保留同目标且按 ordinal 执行相邻、上限与重置规则', (tester) async {
    CgyySubmitInput? captured;
    final allCandidates = const <CgyyReserveAction>[
      _cgyyUiFirstAction,
      _cgyyUiSecondAction,
      _cgyyUiThirdAction,
      CgyyReserveAction(
        venueSiteId: 8,
        reservationDate: '2026-09-03',
        spaceId: 4,
        timeId: 710,
        venueSpaceGroupId: 9,
        timeOrdinal: 3,
        eligibility: ActionEligibility.allowed,
      ),
      CgyyReserveAction(
        venueSiteId: 3,
        reservationDate: '2026-09-04',
        spaceId: 4,
        timeId: 720,
        venueSpaceGroupId: 9,
        timeOrdinal: 3,
        eligibility: ActionEligibility.allowed,
      ),
      CgyyReserveAction(
        venueSiteId: 3,
        reservationDate: '2026-09-03',
        spaceId: 5,
        timeId: 730,
        venueSpaceGroupId: 9,
        timeOrdinal: 3,
        eligibility: ActionEligibility.allowed,
      ),
      CgyyReserveAction(
        venueSiteId: 3,
        reservationDate: '2026-09-03',
        spaceId: 4,
        timeId: 740,
        venueSpaceGroupId: 10,
        timeOrdinal: 3,
        eligibility: ActionEligibility.allowed,
      ),
    ];
    final sameTarget = [
      for (final candidate in allCandidates)
        if (candidate.sameReservationTarget(_cgyyUiFirstAction)) candidate,
    ];
    await _pumpFormLauncher(
      tester,
      target: _cgyyUiFirstAction,
      available: sameTarget,
      actionLabels: {
        uiCgyyActionKey(_cgyyUiFirstAction): '时段一',
        uiCgyyActionKey(_cgyyUiSecondAction): '时段二',
        uiCgyyActionKey(_cgyyUiThirdAction): '时段三',
      },
      onSubmit: (input) async => captured = input,
    );

    await tester.tap(find.text('打开预约表单'));
    await tester.pumpAndSettle();
    expect(find.text('选择预约时段（已选 1 个）'), findsOneWidget);
    expect(_cgyyChip(900), findsOneWidget);
    expect(_cgyyChip(100), findsOneWidget);
    expect(_cgyyChip(700), findsOneWidget);
    expect(_cgyyChip(710), findsNothing);
    expect(_cgyyChip(720), findsNothing);
    expect(_cgyyChip(730), findsNothing);
    expect(_cgyyChip(740), findsNothing);

    await tester.tap(_cgyyChip(700));
    await tester.pumpAndSettle();
    expect(find.text('选择预约时段（已选 1 个）'), findsOneWidget);
    expect(tester.widget<FilterChip>(_cgyyChip(900)).selected, isFalse);
    expect(tester.widget<FilterChip>(_cgyyChip(700)).selected, isTrue);

    await tester.tap(_cgyyChip(100));
    await tester.pumpAndSettle();
    expect(find.text('选择预约时段（已选 2 个）'), findsOneWidget);
    expect(tester.widget<FilterChip>(_cgyyChip(100)).selected, isTrue);
    expect(tester.widget<FilterChip>(_cgyyChip(700)).selected, isTrue);

    await tester.tap(_cgyyChip(900));
    await tester.pumpAndSettle();
    expect(find.text('选择预约时段（已选 1 个）'), findsOneWidget);
    expect(tester.widget<FilterChip>(_cgyyChip(900)).selected, isTrue);
    expect(tester.widget<FilterChip>(_cgyyChip(100)).selected, isFalse);
    expect(tester.widget<FilterChip>(_cgyyChip(700)).selected, isFalse);

    await fixtureFillCgyyForm(tester, joiners: '  张三  ');
    await tester.tap(find.text('提交预约'));
    await tester.pumpAndSettle();
    expect(captured?.actions, hasLength(1));
    expect(identical(captured?.actions.single, _cgyyUiFirstAction), isTrue);
    expect(captured?.joiners, '张三');
  });

  testWidgets('场馆表单把 trim 后为空的参与人说明视为必填', (tester) async {
    var prepareCalls = 0;
    CgyySubmitInput? captured;
    await _pumpFormLauncher(
      tester,
      target: _cgyyUiFirstAction,
      available: const [_cgyyUiFirstAction],
      onSubmit: (input) async {
        prepareCalls++;
        captured = input;
      },
    );

    await tester.tap(find.text('打开预约表单'));
    await tester.pumpAndSettle();
    await fixtureFillCgyyForm(tester, joiners: '   ');
    await tester.tap(find.text('提交预约'));
    await tester.pumpAndSettle();
    expect(prepareCalls, 0);
    expect(find.text('填写预约信息'), findsOneWidget);

    await tester.enterText(fixtureCgyyTextField('参与人说明'), '  张三  ');
    await tester.tap(find.text('提交预约'));
    await tester.pumpAndSettle();
    expect(prepareCalls, 1);
    expect(captured?.joiners, '张三');
  });
}

Future<void> _pumpFormLauncher(
  WidgetTester tester, {
  required CgyyReserveAction target,
  required List<CgyyReserveAction> available,
  Map<String, String> actionLabels = const {},
  required Future<void> Function(CgyySubmitInput) onSubmit,
}) async {
  await tester.binding.setSurfaceSize(const Size(900, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final draft = CgyyFormDraft();
  addTearDown(draft.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              await uiCollectCgyyReservation(
                context,
                target,
                available,
                actionLabels: actionLabels,
                formContext: CgyyFormContext(
                  draft: draft,
                  loadPurposes: (_) async => _purposes,
                  submit: onSubmit,
                ),
              );
            },
            child: const Text('打开预约表单'),
          ),
        ),
      ),
    ),
  );
}

Finder _cgyyChip(int timeId) =>
    find.widgetWithText(FilterChip, switch (timeId) {
      900 => '时段一',
      100 => '时段二',
      700 => '时段三',
      710 => '跨站点时段',
      720 => '跨日期时段',
      730 => '跨空间时段',
      740 => '跨空间组时段',
      _ => '时段 $timeId',
    });

void main() {
  _registerCgyyReservationWriteTests();
}
