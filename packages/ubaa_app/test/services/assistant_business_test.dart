import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';

import 'business_fixture.dart';
import 'business_access.dart';

part 'business_handoff.dart';

void main() {
  handoffTests();
  signTests();
  accessTests();
  late FakeBridgeSessionClient client;
  late LoanWrites writes;
  late AssistantBusiness business;
  late bool current, confirm;
  late int picks, confirmations;
  final phases = <AiPhase>[];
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
    writes = LoanWrites();
    business = AssistantBusiness(
      client,
      writes,
      ihome: () => null,
      report: (_) {},
    );
    phases.clear();
    current = confirm = true;
    picks = confirmations = 0;
    afterPick = () {};
  });
  Future<String> run({
    bool full = false,
    BridgeAiBusiness action = BridgeAiBusiness.loanRenew,
  }) => business.runVerified(
    decisionFor(action),
    onPhase: phases.add,
    prompt: action.name,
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
        afterPick();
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
    expect(
      phases,
      containsAllInOrder([
        AiPhase.confirmation,
        AiPhase.submitting,
        AiPhase.applied,
      ]),
    );
    expect(client.fetchedDynamicSlots.length, greaterThanOrEqualTo(2));
  });
  test('唯一目标无需手选，取消或服务权限变化后不提交', () async {
    confirm = false;
    await run();
    expect(writes.sent, isEmpty);
    afterPick = () {
      current = false;
    };
    confirm = true;
    await run();
    expect(writes.sent, isEmpty);
    expect(picks, 0);
    expect(confirmations, 2);
  });
  test('同名目标换号或续借次数变化均失效', () async {
    afterPick = () {
      client.remoteDynamicData[const LibraryLoansKey()] = const [
        LibraryLoan(id: 'b', title: '借阅一', dueDate: '合成日期', canRenewTimes: 1),
      ];
    };
    expect(await run(), contains('变化'));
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
    expect(phases, containsAllInOrder([AiPhase.submitting, AiPhase.unknown]));
    expect(phases, isNot(contains(AiPhase.applied)));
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

  test('第一页无资格仍查下一页，提交前重查全局唯一性', () async {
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
    client.remoteDynamicData[second] = businessPage(const [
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
    final executor = HandoffWrites();
    final job = AssistantBusiness(
      client,
      executor,
      ihome: () => null,
      report: (_) {},
    );
    await job.runVerified(
      decisionFor(BridgeAiBusiness.bykcSelect),
      prompt: '帮我选课',
      AiBusinessInteraction(
        choose: (r) async =>
            r.choices.isEmpty ? AiBusinessSelection.nextPage : 0,
        confirm: (_, _) async => true,
      ),
      fullAccess: false,
      current: () async => true,
    );
    expect(executor.sent, [action]);
    expect(client.fetchedDynamicSlots, [first, second, first, second]);
  });
}

void signTests() {
  for (final full in [false, true]) {
    final mode = full ? '全权' : '逐条确认';
    for (final (kind, op) in [
      (BykcSignKind.signIn, BridgeAiBusiness.bykcSignIn),
      (BykcSignKind.signOut, BridgeAiBusiness.bykcSignOut),
    ]) {
      test('博雅 $mode ${kind.name}：无签到点不进入确认，提交前复查，回执不可重放', () async {
        final client = FakeBridgeSessionClient();
        final writes = HandoffWrites();
        final service = AssistantBusiness(
          client,
          writes,
          ihome: () => null,
          report: (_) {},
        );
        final phases = <AiPhase>[];
        final reads = <(CoreSlotId, bool)>[];
        var confirms = 0;
        final ui = AiBusinessInteraction(
          choose: (_) async => fail('唯一目标不应要求选择'),
          confirm: (_, _) async {
            confirms++;
            return true;
          },
        );
        Future<String> run(BridgeAiBusinessDecision decision) =>
            service.runVerified(
              decision,
              ui,
              prompt: op.name,
              fullAccess: full,
              current: () async => true,
              onPhase: phases.add,
            );
        final valid = signPage(kind), missing = signPage(kind, hasPoint: false);
        final pages = [missing, valid, missing, valid, valid];
        client.onFetchCoreSlot = (id, force, _) async {
          reads.add((id, force));
          return pages.removeAt(0);
        };
        expect(await run(decisionFor(op)), contains('未提交'));
        expect(phases, [AiPhase.skipped]);
        expect(confirms, 0);
        expect(writes.sent, isEmpty);
        expect(await run(decisionFor(op)), contains('资格已变化'));
        expect(writes.sent, isEmpty);
        expect(confirms, full ? 0 : 1);
        final request = decisionFor(op);
        expect(await run(request), contains('合成回执'));
        expect(await run(request), contains('已处理'));
        expect(confirms, full ? 0 : 2);
        expect(writes.sent, [kind]);
        expect(phases.where((p) => p == AiPhase.submitting), hasLength(1));
        expect(phases, isNot(contains(AiPhase.interaction)));
        expect(reads, List.filled(5, (CoreSlotId.bykcChosen, true)));
      });
    }
  }
}
