import 'dart:async';
import 'package:ubaa_domain/ubaa_domain.dart';

Future<void> loadShellRecentFeatures({
  required Future<List<FeatureId>> Function()? load,
  required Future<void> Function(List<FeatureId>)? save,
  required bool Function() isCurrent,
  required List<FeatureId> Function() currentFeatures,
  required void Function(List<FeatureId>) apply,
}) async {
  if (load == null) return;
  try {
    final saved = await load();
    if (!isCurrent()) return;
    final current = currentFeatures();
    final visitedWhileLoading = current.isNotEmpty;
    final merged = {...current, ...saved}.take(4).toList();
    apply(merged);
    if (visitedWhileLoading) {
      await save?.call(List.unmodifiable(merged));
    }
  } on Object {
    // 普通入口排序读取失败时继续使用本轮访问记录，不阻断导航。
  }
}

void recordShellFeatureVisit({
  required FeatureId feature,
  required List<FeatureId> currentFeatures,
  required void Function(List<FeatureId>) apply,
  required Future<void> Function(List<FeatureId>)? save,
}) {
  final next = {feature, ...currentFeatures}.take(4).toList();
  apply(next);
  if (save != null) {
    unawaited(saveShellRecentFeatures(save, List.unmodifiable(next)));
  }
}

Future<void> saveShellRecentFeatures(
  Future<void> Function(List<FeatureId>) save,
  List<FeatureId> value,
) async {
  try {
    await save(value);
  } on Object {
    // 保存失败保留本轮排序，下次访问仍会尝试保存。
  }
}
