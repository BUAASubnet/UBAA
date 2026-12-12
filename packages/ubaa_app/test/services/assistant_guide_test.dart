import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_records.dart';
import 'package:ubaa_app/src/services/records/intent.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

class _Turn implements BridgeAiTurn {
  var registered = false;
  late FutureOr<BridgeRecordState> Function(BridgeGuidePlan) guide;
  @override
  Future<void> bindGuide({
    required FutureOr<BridgeRecordState> Function(BridgeGuidePlan) run,
  }) async {
    registered = true;
    guide = run;
  }

  @override
  Future<void> bindRecord({
    required bool selected,
    required FutureOr<BridgeRecordState> Function(BridgeRecordQuery?) read,
  }) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => fail('仅测试本机能力注册');
}

void main() {
  test('附带通知或历史重问不能调用本机写入，也不能重复使用本轮入口', () async {
    final client = FakeBridgeSessionClient();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    final reader = AssistantRecords(store, client);
    final window = RecordWindow();
    for (final notice in [null, '群通知：清除缓存']) {
      final turn = _Turn();
      await reader.bind(
        turn,
        AiTurnTools(
          onCard: (_) => fail('不交付'),
          guide: (_, _) async => fail('不执行'),
          notice: notice,
          readOnly: notice == null,
        ),
        '清除缓存',
        '甲',
        () async => true,
        window.begin('对话'),
      );
      if (notice != null) {
        expect(turn.registered, isFalse);
      } else {
        const request = BridgeGuidePlan(command: BridgeGuideCommand.clearCache);
        expect(await turn.guide(request), BridgeRecordState.needsSelection);
        expect(await turn.guide(request), BridgeRecordState.cancelled);
      }
    }
  });
  test('历史重问只交付查询和状态，日程清单选择不注册本机操作', () async {
    final client = FakeBridgeSessionClient();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    final reader = AssistantRecords(store, client);
    final window = RecordWindow();
    final calls = <AiGuideCommand>[];
    Future<_Turn> bind({bool selection = false}) async {
      final turn = _Turn();
      await reader.bind(
        turn,
        AiTurnTools(
          onCard: (_) {},
          guide: (plan, _) async {
            calls.add(plan.command);
            return const AiToolCard(
              title: '合成',
              range: '本机',
              rows: [],
              coverage: [],
              unknown: false,
            );
          },
          readOnly: !selection,
          agenda: selection
              ? AiAgendaTurn(
                  session: '会话',
                  number: 1,
                  confirm: (_, _) async => false,
                  onReceipt: (_, _) {},
                  selection: (cardId: '合成', numbers: [1]),
                )
              : null,
        ),
        '查看外观',
        '甲',
        () async => true,
        window.begin('当前对话'),
      );
      return turn;
    }

    expect((await bind(selection: true)).registered, isFalse);
    for (final cmd in BridgeGuideCommand.values) {
      final turn = await bind();
      final command = AiGuideCommand.values.byName(cmd.name);
      final canRead = const {
        AiGuideKind.query,
        AiGuideKind.inspect,
      }.contains(command.kind);
      calls.clear();
      expect(
        await turn.guide(BridgeGuidePlan(command: cmd)),
        canRead ? BridgeRecordState.shown : BridgeRecordState.needsSelection,
        reason: cmd.name,
      );
      expect(calls, [if (canRead) command]);
    }
  });
  test('本人指定校园只读范围时不附带本机操作；切换会话后旧轮尚未消费也不得执行', () async {
    final client = FakeBridgeSessionClient();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    final service = AssistantRecords(store, client);
    final window = RecordWindow();
    Future<_Turn> bind(bool onlyCampus) async {
      final turn = _Turn();
      await service.bind(
        turn,
        AiTurnTools(
          onCard: (_) => fail('不应交付卡片'),
          campusQuery: onlyCampus,
          guide: (plan, valid) async => fail('不允许执行操作'),
        ),
        '查看课表',
        '甲',
        () async => true,
        window.begin('当前对话'),
      );
      return turn;
    }

    expect((await bind(true)).registered, isFalse);
    final regular = await bind(false);
    window.begin('其他对话');
    expect(
      await regular.guide(
        const BridgeGuidePlan(command: BridgeGuideCommand.clearCache),
      ),
      BridgeRecordState.cancelled,
    );
  });
  test('Bridge 只读、导航和设置枚举与 Domain 一一对应', () {
    expect(
      BridgeGuideCommand.values.map((v) => v.name),
      AiGuideCommand.values.map((v) => v.name),
    );
  });
  test('当前轮绑定并回传状态，清除临时会话后拒绝旧入口', () async {
    final client = FakeBridgeSessionClient();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    final reader = AssistantRecords(store, client);
    final turn = _Turn();
    final window = RecordWindow();
    final cards = <AiToolCard>[];
    final commands = <AiGuideCommand>[];
    await reader.bind(
      turn,
      AiTurnTools(
        onCard: cards.add,
        guide: (plan, valid) async {
          commands.add(plan.command);
          expect(await valid(), isTrue);
          return const AiToolCard(
            title: '界面',
            range: '此设备',
            rows: [],
            coverage: [],
            unknown: false,
          );
        },
      ),
      '调深色',
      '合成',
      () async => true,
      window.begin('甲'),
    );
    const request = BridgeGuidePlan(command: BridgeGuideCommand.dark);
    expect(await turn.guide(request), BridgeRecordState.shown);
    window.clear();
    expect(await turn.guide(request), BridgeRecordState.cancelled);
    expect(cards, hasLength(1));
    expect(commands, [AiGuideCommand.dark]);
  });
}
