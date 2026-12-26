import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show BridgeClient, BridgeError, BridgeReadMeta;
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

  Future<ReadResult<T>> _read<T>(
    Future<(T, rust.BridgeReadMeta)> Function() call,
  ) => _call(() async {
    final (data, meta) = await call();
    return ReadResult(data: data, resolvedRoute: meta.route);
  });

  @override
  Future<ReadResult<RepairPage>> list(RepairListQuery query) =>
      _read(() => _client.repairList(query: query));

  @override
  Future<ReadResult<RepairDetail>> detail(
    RepairListQuery query, {
    required String billId,
    required String billNo,
  }) => _read(
    () => _client.repairDetail(query: query, billId: billId, billNo: billNo),
  );

  @override
  Future<ReadResult<RepairImage>> photo(
    RepairListQuery query, {
    required String billId,
    required String billNo,
    required String fileId,
  }) => _read(
    () => _client.repairPhoto(
      query: query,
      billId: billId,
      billNo: billNo,
      fileId: fileId,
    ),
  );

  @override
  Future<ReadResult<List<RepairOption>>> campuses() =>
      _read(_client.repairCampuses);

  @override
  Future<ReadResult<List<RepairOption>>> communities(String orgId) =>
      _read(() => _client.repairCommunities(orgId: orgId));

  @override
  Future<ReadResult<List<RepairOption>>> buildings(
    String orgId,
    String communityId,
  ) => _read(
    () => _client.repairBuildings(orgId: orgId, communityId: communityId),
  );

  @override
  Future<ReadResult<RepairRequestForm>> requestForm() =>
      _read(_client.repairRequestForm);

  @override
  Future<ReadResult<RepairAppointmentForm>> appointmentForm() =>
      _read(_client.repairRepairForm);

  @override
  Future<ReadResult<RepairReviewView>> review(
    RepairListQuery query,
    RepairReviewTarget target,
  ) => _read(() => _client.repairReview(query: query, target: target));

  @override
  Future<ReadResult<RepairCreated>> create(
    RepairCreateInput input,
    ConnectionMode expectedRoute,
  ) => _read(
    () => _client.repairCreate(input: input, expectedRoute: expectedRoute),
  );

  @override
  Future<ReadResult<RepairReviewView>> reviewSubmit(
    RepairListQuery query,
    RepairReviewInput input,
    ConnectionMode expectedRoute,
  ) => _read(
    () => _client.repairReviewSubmit(
      query: query,
      input: input,
      expectedRoute: expectedRoute,
    ),
  );
}
