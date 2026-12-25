import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/bridge/app_service.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' show Feature;

void main() {
  test('每个功能的遥测名称与协议名称一致', () {
    for (final id in FeatureId.values) {
      final Feature feature = telemetryFeatureFromId(id);
      final wireName = feature.name.replaceAllMapped(
        RegExp('[A-Z]'),
        (match) => '_${match[0]!.toLowerCase()}',
      );
      expect(wireName, id.wireName, reason: id.name);
    }
  });
}
