import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/recovery.dart';

const profile = AiModelProfile(
  id: '',
  name: '示例',
  baseUrl: 'https://one.example.org',
  model: 'demo',
);

class _Turn implements BridgeAiTurn {
  final started = Completer<void>();
  final replies = StreamController<BridgeAiChunk>();
  bool cancelled = false;
  bool released = false;
  @override
  Stream<BridgeAiChunk> chat({required String prompt}) {
    started.complete();
    return replies.stream;
  }

  @override
  void cancel() {
    cancelled = true;
    unawaited(replies.close());
  }

  @override
  void dispose() {
    released = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外调用');
}

void main() {
  late AccountAssistant service;
  late _Turn turn;
  late int requests;
  setUp(() async {
    final accounts = await savedAccounts() as SecureLocalAccountStore;
    final account = (await accounts.read())!.account!;
    turn = _Turn();
    requests = 0;
    service = AccountAssistant(
      AiProfileStore(accounts.materials, account.id),
      open: ({required baseUrl, required model, required apiKey}) async {
        requests++;
        return turn;
      },
    );
    addTearDown(service.dispose);
    await service.save(profile, 'fixture-secret');
  });
  test('编辑连接地址后，测试连接不能把旧密钥发送给新服务', () async {
    final old = (await service.profiles()).single;
    final changed = AiModelProfile(
      id: old.id,
      name: old.name,
      baseUrl: 'https://two.example.org',
      model: old.model,
    );
    await expectLater(service.test(changed, null), throwsA(isA<AiException>()));
    expect(requests, 0);
  });
  test('退出后立即中断等待中的回答，旧页面无法发起新任务', () async {
    final answer = service.chat('测试').toList();
    await turn.started.future;
    service.dispose();
    expect(turn.cancelled, isTrue);
    expect(await answer, isEmpty);
    expect(turn.released, isTrue);
    await expectLater(service.draft('通知'), throwsA(isA<AiException>()));
    expect(requests, 1);
  });
  test('用户停止等待时不必等模型返回下一段', () async {
    final sub = service.chat('提问').listen((_) {});
    await turn.started.future;
    await sub.cancel();
    expect(turn.cancelled, isTrue);
  });
  test('服务限流时从回复订阅交付可操作的提示', () async {
    final done = expectLater(
      service.chat('提问'),
      emitsInOrder([
        emitsError(
          isA<AiException>().having((e) => e.message, '错误', contains('限流')),
        ),
        emitsDone,
      ]),
    );
    await turn.started.future;
    turn.replies.add(
      const BridgeAiChunk(text: '', failure: BridgeAiFailure.rateLimited),
    );
    await turn.replies.close();
    await done;
    expect(turn.released, isTrue);
  });
  test('只向界面交付安全错误，不带服务异常原文', () async {
    final stream = service.chat('提问');
    final done = expectLater(
      stream,
      emitsInOrder([
        '片段',
        emitsError(
          isA<AiException>().having(
            (e) => e.message,
            '错误',
            isNot(contains('fixture-secret')),
          ),
        ),
        emitsDone,
      ]),
    );
    await turn.started.future;
    turn.replies.add(const BridgeAiChunk(text: '片段'));
    turn.replies.addError(StateError('fixture-secret'));
    await turn.replies.close();
    await done;
    expect(turn.released, isTrue);
  });
}
