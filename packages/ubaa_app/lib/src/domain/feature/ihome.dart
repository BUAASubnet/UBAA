import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        IhomeAppeal,
        IhomeConfig,
        IhomeCreateAppealRequest,
        IhomeNotice,
        IhomePage,
        IhomePendingEvaluationDepartment,
        IhomeQuery,
        IhomeReaction,
        IhomeSubmitEvaluationRequest;

import '../common/route.dart';
import '../store/read_result.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        IhomeAppeal,
        IhomeCategory,
        IhomeConfig,
        IhomeCreateAppealRequest,
        IhomeEntry,
        IhomeEvaluation,
        IhomeFilter,
        IhomeHistory,
        IhomeNotice,
        IhomePage,
        IhomePendingEvaluationDepartment,
        IhomeQuery,
        IhomeReaction,
        IhomeReply,
        IhomeScope,
        IhomeSubmitEvaluationRequest;

const int ihomeFirstPage = 1;
const int ihomeDefaultLimit = 15;

/// iHome 使用独立类型化能力，入口仅位于校园服务，不加入首页自动请求。
abstract interface class IhomeService {
  Future<ReadResult<IhomePage>> page(IhomeQuery query);
  Future<ReadResult<IhomeAppeal>> detail(int id, {bool mine = false});
  Future<ReadResult<IhomeConfig>> config();
  Future<ReadResult<List<IhomeNotice>>> notices();
  Future<ReadResult<IhomeNotice>> notice(int id);
  Future<ReadResult<void>> acceptAgreement();
  Future<ReadResult<IhomeAppeal>> setReaction(
    int id,
    IhomeReaction reaction,
    bool enabled,
    ConnectionMode expectedRoute,
  );
  Future<ReadResult<void>> createAppeal(
    IhomeCreateAppealRequest request,
    ConnectionMode expectedRoute,
  );
  Future<ReadResult<IhomePendingEvaluationDepartment?>>
  waitEvaluationDepartment(int appealId);
  Future<ReadResult<IhomePendingEvaluationDepartment?>> submitEvaluation(
    IhomeSubmitEvaluationRequest request,
    ConnectionMode expectedRoute,
  );
}
