import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/agent/adapters/memory_adapter.dart';
import 'package:ubaa_app/src/services/agent/host_resources.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

class _Memories implements AiMemoryService {
  bool enabled = true;
  AiMemory? item;
  int writes = 0;
  @override
  Future<AiMemorySnapshot> read() async => (enabled: enabled, items: [?item]);
  @override
  Future<void> save({
    String? id,
    required AiMemoryKind kind,
    required String topic,
    required String text,
    AiMemoryStudy? study,
  }) async {
    item = AiMemory(
      id: id ?? '本机',
      kind: kind,
      topic: topic,
      text: text,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(++writes),
      inferred: false,
    );
  }

  @override
  Future<void> delete(String id) async {
    writes++;
    item = null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Memories store;
  late AgentMemoryAdapter adapter;
  late AgentHostResourceStore resources;
  setUp(() {
    store = _Memories();
    adapter = AgentMemoryAdapter(store);
    resources = AgentHostResourceStore();
    addTearDown(resources.close);
  });
  Future<BridgePreparedMemory> prepare(BridgeMemoryChange change) async =>
      (await adapter.prepare(change, resources)).preparedMemory!;
  Future<BridgeWriteOutcomeKind> submit(BridgePreparedMemory state) async =>
      (await adapter.submit(
        BridgeAgentHostCall(
          kind: BridgeAgentHostKind.submit,
          memory: state.memory,
          submitToken: BigInt.one,
          hostResourceToken: state.hostResourceToken,
        ),
        resources,
        () async => true,
      )).outcome!.kind;
  const save = BridgeMemoryChange(
    action: BridgeAgentMemoryAction.save,
    kind: BridgeAgentMemoryKind.preference,
    topic: '时间',
    text: '上午',
  );
  test('记忆增改删逐次展示正文和后果，提交后核实且资源不可重放', () async {
    final first = await prepare(save);
    expect(store.writes, 0);
    expect(first.confirmation.target, contains('上午'));
    expect(await submit(first), BridgeWriteOutcomeKind.verified);
    expect(await submit(first), BridgeWriteOutcomeKind.rejected);
    final item = (await adapter.read()).memories!.single;
    final update = await prepare(
      BridgeMemoryChange(
        action: BridgeAgentMemoryAction.update,
        id: item.id,
        version: item.version,
        text: '下午',
      ),
    );
    expect(update.confirmation.target, contains('上午'));
    expect(update.confirmation.target, contains('下午'));
    expect(await submit(update), BridgeWriteOutcomeKind.verified);
    final latest = (await adapter.read()).memories!.single;
    final delete = await prepare(
      BridgeMemoryChange(
        action: BridgeAgentMemoryAction.delete,
        id: latest.id,
        version: latest.version,
      ),
    );
    expect(delete.confirmation.target, contains('下午'));
    expect(delete.confirmation.consequence, contains('删除'));
    expect(await submit(delete), BridgeWriteOutcomeKind.verified);
    expect(store.item, isNull);
    expect(store.writes, 3);
  });
  test('关闭记忆后禁止读取和提交已准备的写入', () async {
    final state = await prepare(save);
    store.enabled = false;
    expect((await adapter.read()).memories, isNull);
    expect(await submit(state), BridgeWriteOutcomeKind.rejected);
    expect(store.writes, 0);
  });
}
