import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../assignments/backend.dart';
part 'data.dart';

/// 研讨室原生验收只使用显式合成数据。
class RoomBackend extends CourseworkBackend {
  RoomBackend({super.state}) {
    signedIn = true;
  }

  final roomReads = <FeatureQuery>[];
  final preparedRooms = <CgyySubmitInput>[];
  final preparedOrders = <int>[];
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
    if (feature != FeatureId.cgyy) {
      return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
    }
    roomReads.add(query);
    final gate = pending;
    if (gate != null) await gate.future;
    if (identical(gate, pending)) pending = null;
    if (failNext || (state == 'first-error' && roomReads.length == 1)) {
      failNext = false;
      throw const BackendException(UbaaErrorCode.networkError);
    }
    if (emptyNext || state == 'empty') {
      emptyNext = false;
      return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
    }
    return roomData(query, state);
  }

  @override
  Future<ActionResult> handleCgyySubmitReservation(
    CgyySubmitInput input,
  ) async {
    preparedRooms.add(input);
    commitCalls++;
    return const ActionResult(
      operation: WriteOperation.cgyySubmitReservation,
      success: true,
      message: '合成操作已提交',
    );
  }

  @override
  Future<ActionResult> handleCgyyCancelOrder(int orderId) async {
    preparedOrders.add(orderId);
    commitCalls++;
    return const ActionResult(
      operation: WriteOperation.cgyyCancelOrder,
      success: true,
      message: '合成操作已提交',
    );
  }
}
