import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../assignments/backend.dart';
part 'data.dart';

/// 显式合成图书馆宿主；复用离线认证并在内存中消费直接写入。
class LibraryBackend extends CourseworkBackend {
  LibraryBackend({super.state}) {
    signedIn = true;
  }
  final libraryReads = <FeatureQuery>[];
  final preparedSeats = <LibbookReserveAction>[];
  final preparedBookings = <(String, int, int)>[];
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
    if (feature != FeatureId.libbook) {
      return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
    }
    libraryReads.add(query);
    final gate = pending;
    if (gate != null) await gate.future;
    if (identical(pending, gate)) pending = null;
    if (failNext || (state == 'first-error' && libraryReads.length == 1)) {
      failNext = false;
      throw const BackendException(UbaaErrorCode.networkError);
    }
    if (emptyNext || state == 'empty') {
      emptyNext = false;
      return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
    }
    return libraryData(query, state);
  }

  @override
  Future<ActionResult> handleLibbookReserve(LibbookReserveAction action) async {
    preparedSeats.add(action);
    commitCalls++;
    return const ActionResult(
      operation: WriteOperation.libbookReserve,
      success: true,
      message: '合成操作已提交',
    );
  }

  @override
  Future<ActionResult> handleLibbookCancelBooking(
    LibbookCancelAction action,
  ) async {
    preparedBookings.add((action.bookingId, action.page, action.limit));
    commitCalls++;
    return const ActionResult(
      operation: WriteOperation.libbookCancelBooking,
      success: true,
      message: '合成操作已提交',
    );
  }
}
