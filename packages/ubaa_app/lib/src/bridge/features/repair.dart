import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show BridgeClient, BridgeError;
import 'package:ubaa_app/domain.dart';

import '../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../bridge_exceptions.dart' show BackendException;
import '../support/mapping.dart' show bridgeMapError;

/// 生产环境随手拍服务：所有读取走既有自动软路由，写入携带 fresh 读取的路线。
final class LiveRepairService implements RepairService {
  const LiveRepairService(this._client);

  final rust.BridgeClient _client;

  Future<T> _call<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on BackendException catch (error, stack) {
      Error.throwWithStackTrace(UbaaErrorMapper.fromException(error), stack);
    } on rust.BridgeError catch (error, stack) {
      Error.throwWithStackTrace(
        UbaaErrorMapper.fromException(bridgeMapError(error)),
        stack,
      );
    } on PanicException catch (_, stack) {
      Error.throwWithStackTrace(
        UbaaErrorMapper.fromCode(UbaaErrorCode.internalError),
        stack,
      );
    }
  }

  @override
  Future<RepairResult<RepairPage>> list(RepairListQuery query) =>
      _call(() async {
        final (data, meta) = await _client.repairList(query: query);
        return RepairResult(data, meta.route);
      });

  @override
  Future<RepairResult<RepairDetail>> detail(
    RepairListQuery query, {
    required String billId,
    required String billNo,
  }) => _call(() async {
    final (data, meta) = await _client.repairDetail(
      query: query,
      billId: billId,
      billNo: billNo,
    );
    return RepairResult(data, meta.route);
  });

  @override
  Future<RepairResult<RepairImage>> photo(
    RepairListQuery query, {
    required String billId,
    required String billNo,
    required String fileId,
  }) => _call(() async {
    final (data, meta) = await _client.repairPhoto(
      query: query,
      billId: billId,
      billNo: billNo,
      fileId: fileId,
    );
    return RepairResult(data, meta.route);
  });

  @override
  Future<RepairResult<List<RepairOption>>> campuses() => _call(() async {
    final (data, meta) = await _client.repairCampuses();
    return RepairResult(data, meta.route);
  });

  @override
  Future<RepairResult<List<RepairOption>>> communities(String orgId) =>
      _call(() async {
        final (data, meta) = await _client.repairCommunities(orgId: orgId);
        return RepairResult(data, meta.route);
      });

  @override
  Future<RepairResult<List<RepairOption>>> buildings(
    String orgId,
    String communityId,
  ) => _call(() async {
    final (data, meta) = await _client.repairBuildings(
      orgId: orgId,
      communityId: communityId,
    );
    return RepairResult(data, meta.route);
  });

  @override
  Future<RepairResult<RepairRequestForm>> requestForm() => _call(() async {
    final (data, meta) = await _client.repairRequestForm();
    return RepairResult(data, meta.route);
  });

  @override
  Future<RepairResult<RepairAppointmentForm>> appointmentForm() =>
      _call(() async {
        final (data, meta) = await _client.repairRepairForm();
        return RepairResult(data, meta.route);
      });

  @override
  Future<RepairResult<RepairReviewView>> review(
    RepairListQuery query,
    RepairReviewTarget target,
  ) => _call(() async {
    final (data, meta) = await _client.repairReview(
      query: query,
      target: target,
    );
    return RepairResult(data, meta.route);
  });

  @override
  Future<RepairResult<RepairCreated>> create(
    RepairCreateInput input,
    ConnectionMode expectedRoute,
  ) => _call(() async {
    final (data, meta) = await _client.repairCreate(
      input: input,
      expectedRoute: expectedRoute,
    );
    return RepairResult(data, meta.route);
  });

  @override
  Future<RepairResult<RepairReviewView>> reviewSubmit(
    RepairListQuery query,
    RepairReviewInput input,
    ConnectionMode expectedRoute,
  ) => _call(() async {
    final (data, meta) = await _client.repairReviewSubmit(
      query: query,
      input: input,
      expectedRoute: expectedRoute,
    );
    return RepairResult(data, meta.route);
  });
}
