import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

/// 宿主测试用记录型 Bridge 替身，包装 [FakeBridgeAdapter] 与 [FakeBridgeSessionClient]。
final class FixtureRecordingBackend {
  FixtureRecordingBackend({
    String accountId = 'student-fixture',
    bool signedIn = false,
  }) : _accountId = accountId,
       _signedIn = signedIn {
    client = _newClient();
  }

  final String _accountId;
  bool _signedIn;
  late FakeBridgeSessionClient client;
  final List<FakeBridgeSessionClient> _clients = <FakeBridgeSessionClient>[];
  Object? writeFailure;

  late final FakeBridgeAdapter adapter = FakeBridgeAdapter(
    openClientFactory: _activeOrNewClient,
    accountClientFactory: (_, _) => _activeOrNewClient(),
  );

  FakeBridgeSessionClient _newClient() {
    final c = FakeBridgeSessionClient(accountId: _accountId)
      ..savedSession = _signedIn
      ..onWrite = (op) async {
        if (writeFailure != null) throw writeFailure!;
        return ActionResult(operation: op, success: true, message: '合成成功');
      };
    _clients.add(c);
    return c;
  }

  FakeBridgeSessionClient _activeOrNewClient() {
    if (client.disposeCalls > 0) {
      client = _newClient();
    }
    return client;
  }

  bool get signedIn => _signedIn;
  set signedIn(bool value) {
    _signedIn = value;
    client.savedSession = value;
  }

  List<CoreSlotId> get fetchedCoreSlots =>
      _clients.expand((c) => c.fetchedCoreSlots).toList();
  List<DynamicResourceKey> get fetchedDynamicSlots =>
      _clients.expand((c) => c.fetchedDynamicSlots).toList();
  List<WriteOperation> get writeOperations =>
      _clients.expand((c) => c.writeOperations).toList();
  int get disposeCalls => _clients.fold(0, (sum, c) => sum + c.disposeCalls);
  int get logoutCalls => _clients.fold(0, (sum, c) => sum + c.logoutCalls);

  void resetReadCalls() {
    for (final c in _clients) {
      c.fetchedCoreSlots.clear();
      c.fetchedDynamicSlots.clear();
      c.localReadCoreSlots.clear();
    }
  }
}
