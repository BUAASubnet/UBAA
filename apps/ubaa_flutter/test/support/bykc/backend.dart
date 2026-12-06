import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../assignments/backend.dart';
part 'data.dart';

/// 显式博雅合成后端；选退只改变内存数据，不读取账号、不进入 FRB。
class BoyaBackend extends CourseworkBackend {
  BoyaBackend({super.state}) {
    signedIn = true;
  }
  final boyaReads = <FeatureQuery>[];
  final selections = <int, bool>{};
  final preparedBoya = <(WriteOperation, int, int?)>[];
  final _viewCounts = <FeatureQueryView, int>{};
  Completer<void>? pending;
  bool failNext = false;
  bool emptyNext = false;
  @override
  Future<FeatureResult> loadFeature(FeatureId feature) =>
      loadFeatureQuery(feature, const FeatureQuery());
  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async {
    if (feature != FeatureId.bykc) {
      return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
    }
    boyaReads.add(query);
    final count = _viewCounts.update(
      query.view,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
    final gate = pending;
    if (gate != null) await gate.future;
    if (identical(gate, pending)) pending = null;
    if (failNext || (state == 'first-error' && count == 1)) {
      failNext = false;
      throw const BackendException(UbaaErrorCode.networkError);
    }
    final empty = emptyNext || state == 'empty';
    emptyNext = false;
    return boyaData(query, state, empty: empty, selections: selections);
  }

  @override
  Future<ActionResult> handleBykcSelect(int courseId) async {
    preparedBoya.add((WriteOperation.bykcSelectCourse, courseId, null));
    commitCalls++;
    selections[courseId] = true;
    return const ActionResult(
      operation: WriteOperation.bykcSelectCourse,
      success: true,
      message: '合成选退成功',
    );
  }

  @override
  Future<ActionResult> handleBykcDeselect(int courseId) async {
    preparedBoya.add((WriteOperation.bykcDeselectCourse, courseId, null));
    commitCalls++;
    selections[courseId] = false;
    return const ActionResult(
      operation: WriteOperation.bykcDeselectCourse,
      success: true,
      message: '合成选退成功',
    );
  }

  @override
  Future<ActionResult> handleBykcSign({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  }) async {
    if (lat != null || lng != null) throw StateError('此合成目标不要求外部定位');
    preparedBoya.add((WriteOperation.bykcSignCourse, courseId, kind.index));
    throw StateError('合成上课只允许准备和取消');
  }
}
