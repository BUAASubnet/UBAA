import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('账号快照按身份生成，本地未命中时保留课表范围', () async {
    final adapter = FakeBridgeAdapter(
      bootstrapFactory: (id, identity) =>
          sampleBootstrapData(accountId: identity, displayName: id),
    );
    final opened = adapter.openAccount(
      configDir: '',
      accountId: 'local',
      expectedIdentity: 'student',
      accountKey: [],
    );
    expect(opened.snapshot.displayProfile?.displayName, 'local');
    final preAuth = await adapter.open(configDir: '');
    final activated = await preAuth.activateAccount(
      accountId: 'login',
      expectedIdentity: 'student',
      accountKey: [],
    );
    expect(activated.displayProfile?.displayName, 'login');
    final client = adapter.accountClients['local']!;
    client.onFetchCoreSlotWithScope = (id, scope, force, cancellation) async =>
        scope;
    expect(
      await client.readLocalCoreSlot(
        CoreSlotId.importedSchedule,
        scopeKey: 'term',
      ),
      isNull,
    );
    client.localCoreFallsThroughToFetch = true;
    expect(
      await client.readLocalCoreSlot(
        CoreSlotId.importedSchedule,
        scopeKey: 'term',
      ),
      'term',
    );
    client.onReadLocalCoreSlot = (id, {scopeKey}) async => null;
    expect(
      await client.readLocalCoreSlot(
        CoreSlotId.importedSchedule,
        scopeKey: 'term',
      ),
      isNull,
    );
  });

  test('专用写回调接收业务参数，通用回调兜底，两条路径各记录一次', () async {
    final client = FakeBridgeSessionClient();
    final wrapper = DelegatingBridgeSessionClient(client);
    client.onBykcSelect = (courseId) async => ActionResult(
      operation: WriteOperation.bykcSelectCourse,
      success: true,
      message: '$courseId',
    );
    client.onWrite = (operation) async =>
        ActionResult(operation: operation, success: false, message: '拒绝');
    expect((await wrapper.bykcSelectCourse(42)).message, '42');
    expect((await wrapper.bykcDeselectCourse(42)).success, isFalse);
    expect(client.writeOperations, [
      WriteOperation.bykcSelectCourse,
      WriteOperation.bykcDeselectCourse,
    ]);
  });
}
