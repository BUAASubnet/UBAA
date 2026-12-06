import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../assignments/backend.dart';
part 'data.dart';

/// 仅显式合成阳光数据；不使用FRB、账号或网络。
class SportsBackend extends CourseworkBackend {
  SportsBackend({super.state}) {
    signedIn = true;
  }
  final queries = <FeatureQuery>[];
  final pinnedReads = <String>[];
  final prepared = <YgdkSubmitInput>[];
  Completer<void>? pending;
  bool failNext = false, emptyNext = false;
  int backgroundReads = 0;
  int recordVersion = 1;
  bool _recordErrorShown = false;
  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    if (feature != FeatureId.ygdk) {
      return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
    }
    backgroundReads++;
    if (state == 'first-error' && backgroundReads == 1) {
      throw const BackendException(UbaaErrorCode.networkError);
    }
    return sportsData(
      const FeatureQuery(),
      state,
      version: recordVersion,
      includeRecords: false,
    );
  }

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async {
    if (feature != FeatureId.ygdk) {
      return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
    }
    queries.add(query);
    if (state == 'first-error' &&
        query.view == FeatureQueryView.ygdkRecords &&
        !_recordErrorShown) {
      _recordErrorShown = true;
      throw const BackendException(UbaaErrorCode.networkError);
    }
    final gate = pending;
    if (gate != null) await gate.future;
    if (identical(gate, pending)) pending = null;
    if (failNext) {
      failNext = false;
      throw const BackendException(UbaaErrorCode.networkError);
    }
    final empty = emptyNext;
    emptyNext = false;
    return sportsData(query, empty ? 'empty' : state, version: recordVersion);
  }

  @override
  Future<ActionResult> handleYgdkSubmit(YgdkSubmitInput input) async {
    prepared.add(input);
    throw StateError('只读测试不允许提交阳光打卡');
  }
}
