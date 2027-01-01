import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_test_support/recovery.dart';

import '../../support/rust_library.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本机账号退出保留独立偏好，清除后删除整个账号目录', (tester) async {
    await initializeRustLibrary();
    final root = await Directory.systemTemp.createTemp('ubaa-account-');
    addTearDown(() => root.delete(recursive: true));
    final accounts = await savedAccounts();
    final account = accounts.activeAccount!;
    final session = AppSession(
      configDir: root.path,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.phase.value, AppPhase.home);
    final previous = accounts.secrets;
    await accounts.writeValue('accent', 'teal');
    await session.logout();
    expect(accounts.activeAccountId, isNull);
    expect(previous.check, throwsA(isA<LocalAccountConflict>()));
    final dir = Directory('${root.path}/accounts/${account.id}');
    expect(await File('${dir.path}/session.enc').exists(), isFalse);
    expect(await File('${dir.path}/user.sqlite').exists(), isTrue);
    final key = await accounts.accountKey(account.id);
    final db = await BridgeSyncStore.open(
      configDir: root.path,
      accountId: account.id,
      accountKey: key,
    );
    try {
      await db.activate();
      expect(
        await db.readValue(domain: ValueDomain.preferences, key: 'accent'),
        '"teal"',
      );
      await db.deactivate();
      await db.close();
    } finally {
      db.dispose();
    }
    await session.beforeLogoutOrClear(account.id, clearData: true);
    expect(await dir.exists(), isFalse);
    expect(accounts.savedAccounts, isEmpty);
  });
}
