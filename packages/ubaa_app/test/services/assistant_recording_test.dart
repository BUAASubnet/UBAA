import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/recovery.dart';

class _Turn extends Fake implements BridgeAiTurn {
  final images = <List<int>>[];
  @override
  Future<String> recognizeRecordingSlide({required List<int> png}) async {
    images.add(png);
    return '光栅常数';
  }

  BridgeRecordingRequest? recording;
  final response = Completer<BridgeRecordingReply>();
  final started = Completer<void>();
  bool released = false;
  @override
  Future<BridgeRecordingReply> askRecording({
    required BridgeRecordingRequest request,
  }) {
    recording = request;
    started.complete();
    return response.future;
  }

  @override
  void dispose() {
    released = true;
  }
}

void main() {
  const profile = AiModelProfile(
    id: '',
    name: '示例',
    baseUrl: 'https://one.example.org',
    model: 'demo',
    consentConfirmed: false,
  );
  late AccountAssistant service;
  late _Turn turn;
  late AiModelProfile selected;
  setUp(() async {
    final accounts = await savedAccounts() as MobileAccountStateStore;
    final account = (await accounts.read())!.account!;
    turn = _Turn();
    service = AccountAssistant(
      AiProfileStore(accounts.materials, account.id),
      configDir: '/fixture',
      openHistory: ({required configDir, required accountId}) =>
          fail('课堂请求不得打开历史'),
      openMemories:
          ({required history, required binding, required accountKey}) =>
              fail('课堂请求不得打开记忆'),
      open:
          ({
            required baseUrl,
            required model,
            required apiKey,
            required options,
            required binding,
          }) async => turn,
    );
    addTearDown(service.dispose);
    await service.save(profile, 'fixture-secret');
    selected = (await service.profiles()).single;
  });
  test('旧配置发图复核接收方、不触碰历史或记忆，错误接收方不得发图', () async {
    final png = Uint8List.fromList([137, 80, 78, 71]);
    await expectLater(
      service.recognizeSlide(png, expectedProfile: profile).single,
      throwsA(isA<AiException>()),
    );
    expect(turn.images, isEmpty);
    expect(
      await service.recognizeSlide(png, expectedProfile: selected).single,
      '光栅常数',
    );
    expect(turn.images.single, png);
    expect(turn.released, isTrue);
  });
  test('旧配置 PPT 问答使用传入的原始页码、毫秒和识别文字，不附带图片', () async {
    const pageQuestion = RecordingStudyRequest(
      courseId: 'c',
      subId: 's',
      resourceGuid: 'g',
      task: RecordingStudyTask.question,
      prompt: '它和波长有何不同？',
      history: [('什么是光栅常数？', '相邻狭缝间距[1]')],
      slide: (page: 7, beginMs: 8123, text: '光栅常数是相邻狭缝间距', local: true),
    );
    final pending = service
        .askRecording(pageQuestion, expectedProfile: selected)
        .single;
    await turn.started.future;
    expect(turn.recording!.history, pageQuestion.history);
    final slide = turn.recording!.slide!;
    expect(slide.page, 7);
    expect(slide.beginMs, BigInt.from(8123));
    expect(slide.text, pageQuestion.slide!.text);
    expect(turn.images, isEmpty);
    turn.response.complete(const BridgeRecordingReply(citations: []));
    await pending;
  });
}
