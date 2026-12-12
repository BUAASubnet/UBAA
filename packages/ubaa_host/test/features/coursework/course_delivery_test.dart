import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_host/src/spoc_files.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

void main() {
  for (final active in [false, true]) {
    test('桌面课件下载完成前不覆盖原文件，页面存活=$active', () async {
      final root = await Directory.systemTemp.createTemp('ubaa-course-test-');
      addTearDown(() => root.delete(recursive: true));
      final target = File('${root.path}/fixture.txt');
      await target.writeAsString('original');
      var current = true;
      final saver = CourseFileSaver(
        SystemBhpanFileSaver(
          operatingSystem: 'linux',
          selectLocation: (_) async => target.path,
        ),
        () => true,
      );
      final destination = (await saver.select('fixture.txt', () => current))!;
      try {
        await File(destination.path).writeAsString('fixture');
        expect(await target.readAsString(), 'original');
        current = active;
        if (current) {
          await destination.deliver(() => current);
          expect(await root.list().map((e) => e.path).toList(), [target.path]);
        } else {
          await expectLater(
            destination.deliver(() => current),
            throwsA(isA<UiError>()),
          );
        }
      } finally {
        await destination.discard();
      }
      expect(await target.readAsString(), active ? 'fixture' : 'original');
      expect(await root.list().map((e) => e.path).toList(), [target.path]);
    });
  }
}
