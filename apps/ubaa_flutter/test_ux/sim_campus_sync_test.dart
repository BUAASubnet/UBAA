import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import 'support/sim_campus_client.dart';
import 'support/real_stack_app.dart';

void main() {
  test('云盘个人目录按学生隔离，目录经重启读回', () async {
    final dir = await Directory.systemTemp.createTemp('pan-');
    addTearDown(() => dir.delete(recursive: true));
    final server = await openSchool(dir);
    final a = (await student(server)).bhpan!;
    const root = BhpanRead(BhpanReadView.personalRoot);
    final item = (await a.read(root)).items.single;
    await a.execute(
      BhpanMutation(
        BhpanMutationKind.createFolder,
        target: item.handle,
        name: '课程复习',
      ),
    );
    await server.close();
    final restored = await openSchool(dir);
    for (final name in ['fixture-user', 'fixture-peer']) {
      final pan = (await student(restored, name)).bhpan!;
      final top = (await pan.read(root)).items.single;
      final rows = (await pan.read(
        BhpanRead(BhpanReadView.directory, target: top.handle),
      )).items;
      expect(rows.any((e) => e.name == '课程复习'), name == 'fixture-user');
    }
  });
  testWidgets('真实 Host 同步仅上传密文，新设备凭恢复码恢复记忆', (tester) async {
    tester.view.physicalSize = const Size(980, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('sync-'),
    ))!;
    addTearDown(() => dir.delete(recursive: true));
    Future<AiService> login() async {
      final stack = (await tester.runAsync(RealStackTestEnv.create))!;
      stack.server.useSchool(dir);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(stack.dispose);
      });
      await tester.pumpWidget(stack.buildHost(key: UniqueKey()));
      await pumpUntilReal(
        tester,
        () => find.byType(TextField).evaluate().length >= 2,
      );
      await tester.enterText(find.byType(TextField).at(0), 'fixture-user');
      await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
      final button = find.widgetWithText(FilledButton, '登录');
      await tester.ensureVisible(button);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await pumpUntilReal(
        tester,
        () => find.byType(AssistantControls).evaluate().isNotEmpty,
      );
      final controls = tester.widget<AssistantControls>(
        find.byType(AssistantControls),
      );
      await tester.runAsync(() => controls.setEnabled(true));
      await pumpUntilReal(
        tester,
        () => find.byType(AssistantEntry).evaluate().isNotEmpty,
      );
      await stack.settleMaterials(tester);
      return tester.widget<AssistantEntry>(find.byType(AssistantEntry)).service;
    }

    final first = await login();
    const marker = 'synthetic-memory-forest-253';
    final code = await tester.runAsync(() async {
      await first.memories.setEnabled(true);
      await first.memories.save(
        kind: AiMemoryKind.preference,
        topic: '学习',
        text: marker,
      );
      await first.sync.enableConfirmed();
      await first.sync.run();
      return first.sync.recoveryCode();
    });
    expect(code != null, isTrue);
    final blobs = Directory('${dir.path}/school-blobs')
        .listSync()
        .whereType<File>()
        .toList();
    expect(blobs, isNotEmpty);
    for (final file in blobs) {
      final body = latin1.decode(file.readAsBytesSync());
      expect(body.contains(marker) || body.contains(code!), isFalse);
    }
    await tester.pumpWidget(const SizedBox());
    final second = await login();
    final restored = await tester.runAsync(() async {
      expect((await second.memories.read()).items, isEmpty);
      await second.sync.enableConfirmed(recoveryCode: code);
      await second.sync.run();
      final same = (await second.memories.read()).items.single.text == marker;
      await second.sync.run(clearConfirmed: true);
      expect((await second.memories.read()).items, isEmpty);
      return same;
    });
    expect(restored, isTrue);
  });
}
