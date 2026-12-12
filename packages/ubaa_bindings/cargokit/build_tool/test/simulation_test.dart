import 'package:build_tool/src/builder.dart';
import 'package:test/test.dart';

void main() {
  test('只有显式开启的桌面与模拟器调试构建启用模拟校园', () {
    for (final platform in ['macosx', 'iphonesimulator', 'iphoneos', null]) {
      for (final mode in BuildConfiguration.values) {
        expect(simulationFlags(null, mode, platform), isEmpty);
        if (mode == BuildConfiguration.debug &&
            ['macosx', 'iphonesimulator'].contains(platform)) {
          expect(
              simulationFlags('1', mode, platform), ['--features', 'ux-sim']);
        } else {
          expect(() => simulationFlags('1', mode, platform), throwsStateError);
        }
      }
    }
  });
}
