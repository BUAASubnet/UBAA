import '../../write_callbacks.dart';

/// 宿主提供的评教提交准备能力。
final class EvaluationDetailAccess {
  const EvaluationDetailAccess({this.prepareWrite});

  final EvaluationSubmitPreparer? prepareWrite;
}
