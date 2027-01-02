import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_test_support/recovery.dart';
import 'package:ubaa_app/platform.dart';

void main() {
  test('退出保留账号和密钥，重新激活后旧会话失效', () async {
    final store = await savedAccounts();
    final account = store.activeAccount!;
    final key = await store.accountKey(account.id);
    final box = store.secrets;
    await store.signOut();
    expect(store.activeAccountId, isNull);
    expect(store.savedAccounts.single.id, account.id);
    await store.activate(account.username, 'new-password');
    expect(await store.accountKey(account.id), key);
    expect(store.sessionEpoch, greaterThan(box.sessionEpoch));
    expect(box.check, throwsA(isA<LocalAccountConflict>()));
  });
}
