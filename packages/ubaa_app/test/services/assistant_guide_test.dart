import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('Bridge 只读、导航和设置枚举与 Domain 一一对应', () {
    expect(
      BridgeGuideCommand.values.map((v) => v.name),
      AiGuideCommand.values.map((v) => v.name),
    );
  });
}
