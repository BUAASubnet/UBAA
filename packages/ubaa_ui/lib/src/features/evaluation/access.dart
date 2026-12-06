import '../../write_callbacks.dart';

/// 宿主提供的评教提交能力。
final class EvaluationDetailAccess {
  const EvaluationDetailAccess({this.submit});

  final EvaluationSubmitExecutor? submit;
}
