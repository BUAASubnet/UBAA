import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/platform/infrastructure/preferences.dart';

void main() {
  test('不同 kind 或不同账号的 AccountPreferences 互不阻塞', () async {
    final gate = Completer<String?>();
    final values = _BlockingMemoryValues({'slow': gate.future});

    final places = AccountPreferences<String>(
      scope: 's',
      kind: 'places',
      values: values,
      decode: (v) => v! as String,
      encode: (v) => v,
    );
    final recents = AccountPreferences<String>(
      scope: 's',
      kind: 'recent_features',
      values: values,
      decode: (v) => v! as String,
      encode: (v) => v,
    );

    await recents.write('u1', 'ok');
    await places.write('u2', 'other-account');

    values.blockReadsForKind = 'places';
    values.unblockedAccountDigestOnlyOnFirstRead = true;
    final slowRead = places.read('u1');

    // 不同 kind（recent_features）和不同 account（u2）应立即完成，不被 slowRead 阻塞
    final fastRecents = await recents
        .read('u1')
        .timeout(const Duration(milliseconds: 200));
    final fastOtherAccount = await places
        .read('u2')
        .timeout(const Duration(milliseconds: 200));
    expect(fastRecents, 'ok');
    expect(fastOtherAccount, 'other-account');

    gate.complete('"done"');
    expect(await slowRead, 'done');
  });

  test('同键读写与 migrateAccount 保持严格串行顺序', () async {
    final values = MemoryPreferenceValues();
    final store = AccountPreferences<int>(
      scope: 's',
      kind: 'counter',
      values: values,
      decode: (v) => v! as int,
      encode: (v) => v,
    );

    await store.write('old', 1);
    final events = <String>[];
    final f1 = store.update('old', (v) {
      events.add('u1:$v');
      return (v ?? 0) + 1;
    });
    final f2 = store.migrateAccount('old', 'new').then((migrated) {
      events.add('migrate:$migrated');
      return migrated;
    });
    final f3 = store.read('new').then((v) {
      events.add('readNew:$v');
      return v;
    });
    await Future.wait([f1, f2, f3]);
    expect(events, ['u1:1', 'migrate:true', 'readNew:2']);
    expect(await store.read('old'), isNull);
  });

  test('空账号调用 read/write/update/clear 返回失败 Future 而非同步抛出', () async {
    final store = AccountPreferences<int>(
      scope: 's',
      kind: 'counter',
      values: MemoryPreferenceValues(),
      decode: (v) => v! as int,
      encode: (v) => v,
    );

    for (final bad in ['', '   ']) {
      await expectLater(store.read(bad), throwsArgumentError);
      await expectLater(store.write(bad, 1), throwsArgumentError);
      await expectLater(
        store.update(bad, (v) => (v ?? 0) + 1),
        throwsArgumentError,
      );
      await expectLater(store.clear(bad), throwsArgumentError);
    }
  });
}

class _BlockingMemoryValues implements PreferenceValues {
  _BlockingMemoryValues(this._gates);
  final Map<String, Future<String?>> _gates;
  final Map<String, String> _values = {};
  String? blockReadsForKind;
  bool unblockedAccountDigestOnlyOnFirstRead = false;
  bool _blockedOnce = false;

  @override
  Future<String?> read(String key) async {
    if (blockReadsForKind != null &&
        key.contains('.$blockReadsForKind.') &&
        (!unblockedAccountDigestOnlyOnFirstRead || !_blockedOnce)) {
      _blockedOnce = true;
      return _gates['slow']!;
    }
    return _values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    _values.remove(key);
  }
}
