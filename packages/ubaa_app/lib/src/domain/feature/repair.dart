import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        RepairAppointmentForm,
        RepairCreateInput,
        RepairCreated,
        RepairDetail,
        RepairImage,
        RepairListQuery,
        RepairOption,
        RepairPage,
        RepairRequestForm,
        RepairReviewInput,
        RepairReviewTarget,
        RepairReviewView;

import '../common/route.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        RepairAppointmentForm,
        RepairChoice,
        RepairCreateInput,
        RepairCreated,
        RepairDetail,
        RepairField,
        RepairImage,
        RepairKind,
        RepairListQuery,
        RepairOption,
        RepairPage,
        RepairPhoto,
        RepairPhotoUpload,
        RepairProgress,
        RepairRecord,
        RepairRequestForm,
        RepairReviewInput,
        RepairReviewState,
        RepairReviewTarget,
        RepairReviewView,
        RepairScores;

/// 随手拍单次读取携带的路线。
class RepairResult<T> {
  const RepairResult(this.data, this.route);
  final T data;
  final ConnectionMode route;
}

/// 随手拍独立类型化能力：列表、详情、照片、动态目录、评价与单次写入。
///
/// 不加入首页自动请求；所有写操作都由调用方携带 fresh 读取得到的
/// [ConnectionMode] 作为 `expectedRoute`，并在失败时按结果未知处理。
abstract interface class RepairService {
  Future<RepairResult<RepairPage>> list(RepairListQuery query);

  Future<RepairResult<RepairDetail>> detail(
    RepairListQuery query, {
    required String billId,
    required String billNo,
  });

  Future<RepairResult<RepairImage>> photo(
    RepairListQuery query, {
    required String billId,
    required String billNo,
    required String fileId,
  });

  Future<RepairResult<List<RepairOption>>> campuses();

  Future<RepairResult<List<RepairOption>>> communities(String orgId);

  Future<RepairResult<List<RepairOption>>> buildings(
    String orgId,
    String communityId,
  );

  Future<RepairResult<RepairRequestForm>> requestForm();

  Future<RepairResult<RepairAppointmentForm>> appointmentForm();

  Future<RepairResult<RepairReviewView>> review(
    RepairListQuery query,
    RepairReviewTarget target,
  );

  Future<RepairResult<RepairCreated>> create(
    RepairCreateInput input,
    ConnectionMode expectedRoute,
  );

  Future<RepairResult<RepairReviewView>> reviewSubmit(
    RepairListQuery query,
    RepairReviewInput input,
    ConnectionMode expectedRoute,
  );
}
