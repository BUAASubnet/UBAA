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
import '../store/read_result.dart';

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

/// 随手拍独立类型化能力：列表、详情、照片、动态目录、评价与单次写入。
///
/// 不加入首页自动请求；所有写操作都由调用方携带 fresh 读取得到的
/// [ConnectionMode] 作为 `expectedRoute`，并在失败时按结果未知处理。
abstract interface class RepairService {
  Future<ReadResult<RepairPage>> list(RepairListQuery query);

  Future<ReadResult<RepairDetail>> detail(
    RepairListQuery query, {
    required String billId,
    required String billNo,
  });

  Future<ReadResult<RepairImage>> photo(
    RepairListQuery query, {
    required String billId,
    required String billNo,
    required String fileId,
  });

  Future<ReadResult<List<RepairOption>>> campuses();

  Future<ReadResult<List<RepairOption>>> communities(String orgId);

  Future<ReadResult<List<RepairOption>>> buildings(
    String orgId,
    String communityId,
  );

  Future<ReadResult<RepairRequestForm>> requestForm();

  Future<ReadResult<RepairAppointmentForm>> appointmentForm();

  Future<ReadResult<RepairReviewView>> review(
    RepairListQuery query,
    RepairReviewTarget target,
  );

  Future<ReadResult<RepairCreated>> create(
    RepairCreateInput input,
    ConnectionMode expectedRoute,
  );

  Future<ReadResult<RepairReviewView>> reviewSubmit(
    RepairListQuery query,
    RepairReviewInput input,
    ConnectionMode expectedRoute,
  );
}
