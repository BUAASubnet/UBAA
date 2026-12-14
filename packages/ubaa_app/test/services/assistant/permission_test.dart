import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/recovery.dart';
import '../assistant_agenda_fakes.dart';
import '../assistant_storage_fakes.dart';

class _Turn extends FakeAssistantTurn {
  final decisions = <BridgeAgentDecision>[];
  @override
  Future<bool> replyInteraction({
    required BridgeAgentTicket ticket,
    required BridgeAgentReply reply,
  }) async {
    decisions.add(reply.decision!);
    return true;
  }

  void request(List<String> names) {
    for (final (index, name) in names.indexed) {
      replies.add(
        BridgeAgentEvent(
          turnId: BigInt.one,
          kind: BridgeAgentEventKind.need,
          need: BridgeAgentNeed(
            kind: BridgeAgentNeedKind.permission,
            confirmations: const [],
            category: BridgeAgentCategory(
              kind: BridgeAgentCategoryKind.daily,
              name: name,
            ),
            ticket: BridgeAgentTicket(
              turnId: BigInt.one,
              ticketId: BigInt.from(index + 1),
              authGeneration: BigInt.one,
            ),
          ),
        ),
      );
    }
    finish('完成');
  }
}

void main() {
  for (final (choice, decision) in [
    (AiTaskPermissionChoice.once, BridgeAgentDecision.allowOnce),
    (AiTaskPermissionChoice.always, BridgeAgentDecision.allowAlways),
    (AiTaskPermissionChoice.deny, BridgeAgentDecision.deny),
  ]) {
    test('同轮各子域共享 $choice，已持续授权的类别不再询问', () async {
      final accounts = await savedAccounts() as SecureLocalAccountStore;
      final account = (await accounts.read())!.account!;
      final turn = _Turn();
      final history = FakeAiHistory();
      final service = AccountAssistant(
        AiProfileStore(accounts.materials, account.id),
        configDir: '/fixture',
        checkInput: ({required text}) => false,
        capture: (binding) async => FakeAccount(),
        openAgent: (scope, config, service, history) async => turn,
        openHistory: ({required configDir, required accountId}) async =>
            history,
      );
      addTearDown(service.dispose);
      await service.save(
        AiModelProfile(
          id: '',
          name: '示例',
          baseUrl: 'https://one.example.org',
          model: 'demo',
          permissions: AiProfilePermissions(
            categories: {AiDataCategory.grades},
          ),
        ),
        'fixture-secret',
      );
      final selected = (await service.profiles()).single;
      final cards = <AiDataCategory>[];
      final output = service
          .chat(
            '测试',
            conversationId: '对话',
            expectedProfile: selected,
            tools: testChatTools((event) {
              if (event is AiTaskPermission) {
                cards.add(event.category);
                event.respond(choice);
              }
            }),
          )
          .toList();
      await turn.started.future;
      turn.request(['bhpan', 'credits', 'cloud_print', 'spoc_files']);
      await turn.replies.close();
      expect(await output, ['完成']);
      expect(cards, [AiDataCategory.files]);
      expect(
        history.lastPage.marks,
        choice == AiTaskPermissionChoice.once ? 1 : 0,
      );
      expect(history.lastPage.savedOnce, choice == AiTaskPermissionChoice.once);
      expect(turn.decisions, [
        decision,
        BridgeAgentDecision.allowAlways,
        decision,
        decision,
      ]);
      expect(
        (await service.profiles()).single.allows(AiDataCategory.files),
        choice == AiTaskPermissionChoice.always,
      );
    });
  }
}
