import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'support/sim_campus_client.dart';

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
}
