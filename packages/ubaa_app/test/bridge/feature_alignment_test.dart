import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/diagnostic_operation.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/bridge/app_service.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' show Feature;

String _camelToSnake(String name) => name.replaceAllMapped(
  RegExp('[A-Z]'),
  (match) => '_${match[0]!.toLowerCase()}',
);

void main() {
  test('每个功能的遥测名称与协议名称一致', () {
    for (final id in FeatureId.values) {
      final Feature feature = telemetryFeatureFromId(id);
      expect(_camelToSnake(feature.name), id.wireName, reason: id.name);
      expect(telemetryFeatureWireName(feature), id.wireName, reason: id.name);
    }
  });

  test('全部 Feature 的 wire 名称符合 snake_case、无重复且可双向还原', () {
    final seen = <String>{};
    for (final feature in Feature.values) {
      final wireName = telemetryFeatureWireName(feature);
      expect(wireName, _camelToSnake(feature.name), reason: feature.name);
      expect(
        seen.add(wireName),
        isTrue,
        reason: 'duplicate wireName: $wireName',
      );
      expect(telemetryFeatureFromWire(wireName), feature, reason: feature.name);
    }
    expect(seen.length, Feature.values.length);
  });

  test('DiagnosticOperation.serviceFeatures 与遥测 Feature 和本地诊断域白名单对齐', () {
    const localDiagnosticFeatures = <String>{
      'home_todos',
      'course_hub',
      'cache',
      'app_service',
      'agenda',
    };

    for (final localFeature in localDiagnosticFeatures) {
      expect(
        telemetryFeatureFromWire(localFeature),
        isNull,
        reason: '本地白名单不应与遥测 Feature 重叠: $localFeature',
      );
    }

    for (final feature in DiagnosticOperation.serviceFeatures) {
      final isTelemetry = telemetryFeatureFromWire(feature) != null;
      final isLocal = localDiagnosticFeatures.contains(feature);
      expect(
        isTelemetry || isLocal,
        isTrue,
        reason:
            '未登记的 DiagnosticOperation.serviceFeature: $feature'
            '（新遥测域请接入 Feature；纯本地诊断域请加入 localDiagnosticFeatures，无需新建遥测枚举）',
      );
    }
  });
}
