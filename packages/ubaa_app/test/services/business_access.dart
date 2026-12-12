import 'dart:async';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/recovery.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';

import 'business_fixture.dart';
import 'assistant_storage_fakes.dart';

class _Model implements BridgeAiTurn {
  _Model(this.file);
  final bool file;
  int proposals = 0;
  int checks = 0;
  @override
  Future<BridgeAiAgendaReceipt?> prepareActions({
    required BridgeAiConversation conversation,
    required BridgeAiAgendaInput input,
    required FutureOr<BridgeAiAgendaReply> Function(BridgeAiAgendaRequest) host,
  }) async {
    expect(input.mode, BridgeAiActionMode.businessEnabled);
    return null;
  }

  @override
  Stream<BridgeAiChunk> chat({
    required String prompt,
    required BridgeAiConversation conversation,
  }) => const Stream.empty();
  @override
  Future<BridgeAiNext> finishActions({
    required BridgeAiConversation conversation,
  }) async => BridgeAiNext(
    requestCampus: false,
    chooseCampus: false,
    business: file ? BridgeAiBusiness.spocSubmit : BridgeAiBusiness.loanRenew,
  );
  @override
  Future<BridgeAiBusiness> bindBusiness({required String prompt}) async {
    expect(prompt, file ? '提交文件作业' : '请续借我 12/20 到期的图书');
    proposals++;
    return file ? BridgeAiBusiness.spocSubmit : BridgeAiBusiness.loanRenew;
  }

  @override
  Future<BridgeAiBusinessDecision?> verifyBusiness({
    required String prompt,
    required BridgeAiBusiness proposed,
  }) async {
    expect(prompt, file ? '提交文件作业' : '请续借我 12/20 到期的图书');
    checks++;
    expect(
      proposed,
      file ? BridgeAiBusiness.spocSubmit : BridgeAiBusiness.loanRenew,
    );
    return BridgeAiBusinessDecision(
      allowChoice: false,
      preferred: const [],
      plan: BridgeAiBusinessPlan(
        operation: proposed,
        day: file ? null : '12/20',
        terms: const [],
        exclude: const [],
      ),
    );
  }

  @override
  void cancel() {}
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不应使用普通对话、资料或历史');
}

void accessTests() {
  for (final file in [false, true]) {
    for (final ordinary in [false, true]) {
      _businessAccess(file: file, ordinary: ordinary);
    }
  }
}

void _businessAccess({required bool file, required bool ordinary}) {
  for (final mode in ['账号切换', '撤销全部权限', '更换服务', '停止办理', '正常']) {
    test(
      '${ordinary ? '普通' : '快捷'}${file ? '文件' : '续借'}办理时$mode：只认本轮账号、服务、权限和任务',
      () async {
        final accounts = await savedAccounts() as SecureLocalAccountStore;
        final id = (await accounts.read())!.account!.id;
        final store = AiProfileStore(accounts.materials, id);
        final client = FakeBridgeSessionClient();
        final stub = _Model(file);
        var submissions = 0;
        final writes = LoanWrites();
        final service = AccountAssistant(
          store,
          configDir: '/fixture',
          checkInput: ({required text}) => false,
          temporary: FakeAiPage.new,
          business: AssistantBusiness(
            client,
            writes,
            ihome: () => null,
            report: (_) {},
          ),
          open:
              ({
                required baseUrl,
                required model,
                required apiKey,
                required binding,
              }) async => stub,
        );
        addTearDown(service.dispose);
        AiProfile profile(String id, bool full) => AiProfile(
          id: id,
          name: '服务',
          baseUrl: 'https://example.invalid',
          model: 'test',
          apiKey: 'demo',
          fullAccess: full,
        );
        await store.save(profile('', true));
        final selected = (await service.profiles()).single;
        expect(selected.fullAccess, isTrue);
        final reached = Completer<void>();
        final release = Completer<void>();
        client.onFetchDynamicSlot = (key, force, _) async {
          expect(key, const LibraryLoansKey());
          expect(force, isTrue);
          if (!reached.isCompleted) reached.complete();
          await release.future;
          final now = homeCampusTime(DateTime.now());
          return [
            LibraryLoan(
              id: 'a',
              title: '合成',
              dueDate: '${now.year}-12-20',
              canRenewTimes: 1,
            ),
          ];
        };
        var dismissed = 0;
        final interaction = AiBusinessInteraction(
          dismiss: () => dismissed++,
          files: (kind, current, {criteria}) async {
            expect(file, isTrue);
            expect(kind, AiFileKind.spocSubmit);
            expect(await current(), isTrue);
            reached.complete();
            await release.future;
            if (!await current()) return '已取消';
            submissions++;
            return '已提交作业';
          },
          choose: (r) async {
            expect(file, isFalse);
            expect(r.submit, isTrue);
            return 0;
          },
          confirm: (_, _) async => fail('全部权限不重复确认'),
        );
        final stream = service.chat(
          file ? '提交文件作业' : '请续借我 12/20 到期的图书',
          expectedProfile: selected,
          tools: AiTurnTools(
            onCard: (_) => fail('不经模型转述'),
            business: ordinary ? null : interaction,
            onBusiness: ordinary ? () => interaction : null,
            agenda: ordinary
                ? AiAgendaTurn(
                    session: Object(),
                    number: 1,
                    confirm: (_, _) async => false,
                    onReceipt: (_, _) => fail('业务不能伪装成日程'),
                  )
                : null,
          ),
        );
        final results = <String>[];
        final done = Completer<void>();
        final sub = stream.listen(
          results.add,
          onDone: done.complete,
          onError: done.completeError,
        );
        await Future.any([reached.future, done.future]);
        expect(reached.isCompleted, isTrue);
        switch (mode) {
          case '账号切换':
            await SecureLocalAccountStore(
              accounts.materials,
            ).retain('fixture-b', retainSession: true);
          case '撤销全部权限':
            await store.save(profile(selected.id, false));
          case '更换服务':
            await store.save(profile('', true));
          case '停止办理':
            await sub.cancel();
            expect(dismissed, 1);
        }
        release.complete();
        if (mode != '停止办理') await done.future;
        expect(stub.proposals, ordinary ? 0 : 1);
        expect(stub.checks, 1);
        expect(writes.sent, hasLength(!file && mode == '正常' ? 1 : 0));
        expect(submissions, file && mode == '正常' ? 1 : 0);
        if (mode == '正常') {
          expect(results.single, contains(file ? '已提交作业' : '合成日期'));
        }
      },
    );
  }
}
