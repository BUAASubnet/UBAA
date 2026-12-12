import 'dart:async';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/recovery.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/session/app_session_writes.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';

part 'business_handoff.dart';
part 'business_access.dart';
part 'business_reactions.dart';

class _Writes implements AppSessionWrites {
  final sent = <Object>[];
  bool unknown = false;
  @override
  Future<ActionResult> libraryLoanRenew(LibraryLoanRenewRequest request) async {
    sent.add(request);
    if (unknown) throw StateError('不能显示的异常正文');
    return const ActionResult(
      operation: WriteOperation.libraryLoanRenew,
      success: true,
      message: '续借到合成日期',
    );
  }

  @override
  Future<ActionResult> bykcDeselectCourse(BykcDeselectAction action) async {
    sent.add(action.courseId);
    return const ActionResult(
      operation: WriteOperation.bykcDeselectCourse,
      success: true,
      message: '已退选',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外写入');
}

void main() {
  handoffTests();
  _accessTests();
  _reactions();
  late FakeBridgeSessionClient client;
  late _Writes writes;
  late AssistantBusiness business;
  late bool current, confirm;
  late int picks, confirmations;
  late void Function() afterPick;
  const book = LibraryLoan(
    id: '本机编号',
    title: '借阅一',
    dueDate: '合成日期',
    canRenewTimes: 1,
  );
  setUp(() {
    client = FakeBridgeSessionClient();
    client.remoteDynamicData[const LibraryLoansKey()] = const [
      book,
      LibraryLoan(id: 'b', title: '不可续借', canRenewTimes: 0),
    ];
    writes = _Writes();
    business = AssistantBusiness(
      client,
      writes,
      ihome: () => null,
      report: (_) {},
    );
    current = confirm = true;
    picks = confirmations = 0;
    afterPick = () {};
  });
  Future<String> run({
    bool full = false,
    BridgeAiBusiness action = BridgeAiBusiness.loanRenew,
  }) => business.run(
    action,
    AiBusinessInteraction(
      choose: (request) async {
        picks++;
        expect(request.choices, hasLength(1));
        expect(request.choices.single, isNot(contains('本机编号')));
        afterPick();
        return 0;
      },
      confirm: (label, title) async {
        confirmations++;
        return confirm;
      },
    ),
    fullAccess: full,
    current: () async => current,
  );
  test('从真实候选逐笔确认，再读后才提交；只交付真实回执', () async {
    expect(await run(), contains('续借到合成日期'));
    expect((writes.sent.single as LibraryLoanRenewRequest).loanId, '本机编号');
    expect(confirmations, 1);
    expect(client.fetchedDynamicSlots.length, greaterThanOrEqualTo(2));
  });
  test('全部权限仍要选择目标且不能在取消或服务权限变更后提交', () async {
    confirm = false;
    await run();
    expect(writes.sent, isEmpty);
    afterPick = () {
      current = false;
    };
    await run(full: true);
    expect(writes.sent, isEmpty);
    expect(picks, 2);
    expect(confirmations, 1);
  });
  test('同名目标换号或续借次数变化均失效', () async {
    afterPick = () {
      client.remoteDynamicData[const LibraryLoansKey()] = const [
        LibraryLoan(id: 'b', title: '借阅一', dueDate: '合成日期', canRenewTimes: 1),
      ];
    };
    expect(await run(full: true), contains('变化'));
    expect(writes.sent, isEmpty);
  });
  test('提交失联不重放、不泄露异常、不假报成功', () async {
    writes.unknown = true;
    final result = await run(full: true);
    expect(writes.sent, hasLength(1));
    expect(result, contains('核对'));
    expect(
      client.fetchedDynamicSlots.whereType<LibraryLoansKey>(),
      hasLength(3),
    );
    expect(result, contains('合成日期'));
    expect(result, isNot(contains('异常正文')));
    expect(confirmations, 0);
  });
  test('博雅退选只用课程编号，写前资格变为未知立即拦截', () async {
    FeatureResult chosen(ActionEligibility status) => FeatureResult.success(
      resolvedRoute: ConnectionMode.direct,
      details: [
        FeatureDetail(
          title: '合成博雅',
          presentation: const BykcChosenPresentation(
            recordId: 12,
            courseId: 24,
            courseName: '合成博雅',
          ),
          actions: [BykcDeselectAction(courseId: 24, eligibility: status)],
        ),
      ],
    );
    client.remoteCoreData[CoreSlotId.bykcChosen] = chosen(
      ActionEligibility.allowed,
    );
    await run(action: BridgeAiBusiness.bykcDeselect);
    expect(writes.sent, [24]);
    afterPick = () {
      client.remoteCoreData[CoreSlotId.bykcChosen] = chosen(
        ActionEligibility.unknown,
      );
    };
    await run(action: BridgeAiBusiness.bykcDeselect);
    expect(writes.sent, [24]);
  });

  test('第一页无资格仍可翻页，提交前只重查选中页', () async {
    const first = BykcCoursesKey(all: true);
    const second = BykcCoursesKey(all: true, page: 2);
    client.remoteDynamicData[first] = const FeatureResult.empty(
      resolvedRoute: ConnectionMode.direct,
      pagination: FeaturePagination(page: 1, size: 8, total: 10),
    );
    const action = BykcSelectAction(
      courseId: 7,
      eligibility: ActionEligibility.allowed,
    );
    client.remoteDynamicData[second] = _page(const [
      FeatureDetail(
        title: '第二页',
        presentation: BykcCoursePresentation(
          id: 7,
          courseName: '第二页',
          status: BykcCourseStatus.available,
        ),
        actions: [action],
      ),
    ]);
    final executor = _Handoff();
    final job = AssistantBusiness(
      client,
      executor,
      ihome: () => null,
      report: (_) {},
    );
    await job.run(
      BridgeAiBusiness.bykcSelect,
      AiBusinessInteraction(
        choose: (r) async =>
            r.choices.isEmpty ? AiBusinessSelection.nextPage : 0,
        confirm: (_, _) async => true,
      ),
      fullAccess: false,
      current: () async => true,
    );
    expect(executor.sent, [action]);
    expect(client.fetchedDynamicSlots, [first, second, second]);
  });
}
