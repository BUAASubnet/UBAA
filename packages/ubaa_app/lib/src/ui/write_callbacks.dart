import 'package:ubaa_app/domain.dart';
import 'features/coursework/signin_qr_sheet.dart' show SigninQrImageSaver;

export 'features/coursework/signin_qr_sheet.dart' show SigninQrImageSaver;

/// 按排课标识和时间偏移读取二维码内容。
typedef SigninCourseQrFetcher =
    Future<String> Function(String courseId, Duration offset);

/// 按排课标识读取最新签到状态，已签到返回 true；读取失败抛错。
typedef SigninStatusChecker = Future<bool> Function(String courseId);

/// 发起扫码签到。`actionTarget` 为空时直接按二维码中的课程签到；
/// 否则在课程不匹配时由界面确认。取消返回 null，提交后保留业务结果与刷新问题。
typedef SigninScanRunner =
    Future<ActionResult?> Function(
      String? actionTarget,
      Future<bool> Function() confirmMismatch,
    );

/// 签到二维码、保存、状态检查与扫码回调。
typedef SigninCallbacks = ({
  SigninCourseQrFetcher? fetchQr,
  SigninQrImageSaver? saveQr,
  SigninStatusChecker? checkStatus,
  SigninScanRunner? scan,
});

const SigninCallbacks emptySigninCallbacks = (
  fetchQr: null,
  saveQr: null,
  checkStatus: null,
  scan: null,
);

/// 批次回执和异常共用核对提示，保留宿主记录的诊断编号。
EvaluationSubmitExecutor? evaluationSubmitWithFeedback(
  EvaluationSubmitExecutor? execute,
) {
  if (execute == null) return null;
  return (targets) async {
    final ActionResult result;
    try {
      result = await execute(targets);
    } on UiError catch (issue) {
      if (issue.action != UiErrorAction.verify) rethrow;
      return ActionResult(
        operation: WriteOperation.evaluationSubmitCourses,
        success: false,
        message: issue.message,
        issue: issue,
      );
    }
    final batch = result.evaluationResult;
    if (batch == null || !batch.outcomeUnknown) return result;
    final message = batch.items
        .where((item) => item.outcome == EvaluationCourseOutcome.outcomeUnknown)
        .firstOrNull
        ?.message;
    final issue = result.issue;
    if (issue != null && issue.action == UiErrorAction.verify) {
      return result.withIssue(issue.withPresentation(message: message));
    }
    return result.withIssue(
      UiError(
        code: UbaaErrorCode.outcomeUnknown,
        title: '结果待核对',
        message: message ?? '评教结果未确认，请刷新课程后核对，勿重复提交',
      ),
    );
  };
}

/// 博雅上课和下课仅使用课程动作，不接收备用坐标。
typedef BykcSignStarter = Future<void> Function(BykcSignAction action);

typedef BykcSignExecutor = Future<ActionResult> Function(BykcSignAction action);

/// 图书馆预约启动回调；不得从展示字段重建目标或资格。
typedef LibbookReserveStarter =
    Future<void> Function(LibbookReserveAction action);

/// 图书馆预约直接写入回调。
typedef LibbookReserveExecutor =
    Future<ActionResult> Function(LibbookReserveAction action);

/// 图书馆取消启动回调；不得从展示字段重建目标、资格或分页。
typedef LibbookCancelStarter =
    Future<void> Function(LibbookCancelAction action);

/// 图书馆取消直接写入回调。
typedef LibbookCancelExecutor =
    Future<ActionResult> Function(LibbookCancelAction action);

/// 研讨室取消启动回调；不得从展示字段重建编号、状态或时间。
typedef CgyyCancelStarter = Future<void> Function(CgyyCancelAction action);

/// 研讨室取消直接写入回调。
typedef CgyyCancelExecutor =
    Future<ActionResult> Function(CgyyCancelAction action);

/// 教学评教启动回调；不得从展示字段重建任务、问卷、课程或教师代码。
typedef EvaluationSubmitStarter =
    Future<ActionResult?> Function(List<EvaluationSubmitTarget> targets);

/// 教学评教直接写入回调。
typedef EvaluationSubmitExecutor =
    Future<ActionResult> Function(List<EvaluationSubmitTarget> targets);

/// 阳光打卡启动回调。
typedef YgdkSubmitStarter = Future<void> Function(YgdkSubmitInput input);

/// 阳光打卡直接写入回调。
typedef YgdkSubmitExecutor =
    Future<ActionResult> Function(YgdkSubmitInput input);

/// SPOC 作业提交选中的本地文件：只交付位置与名称，内容由 Core 有界读取。
final class SpocSubmitFile {
  const SpocSubmitFile({required this.path, required this.name, this.release});
  final String path, name;
  final Future<void> Function()? release;
}

/// SPOC 文件作业提交：目标来自读取层的 typed action，不在界面重建。
final class SpocSubmitInput {
  const SpocSubmitInput({required this.action, required this.file});
  final SpocSubmitAction action;
  final SpocSubmitFile file;
}

typedef SpocSubmitStarter = Future<void> Function(SpocSubmitInput input);

/// SPOC 作业直接写入回调。
typedef SpocSubmitExecutor =
    Future<ActionResult> Function(
      SpocSubmitAction action,
      String path,
      String name,
    );

/// 选择要提交的本机文件；取消返回 null。
typedef SpocSubmitFilePicker = Future<SpocSubmitFile?> Function();

/// 阳光打卡照片选择回调。
typedef YgdkPhotoPicker = Future<YgdkPhotoInput?> Function();

/// 研讨室预约启动回调。
typedef CgyyReservationStarter = Future<void> Function(CgyySubmitInput input);

/// 研讨室预约直接写入回调。
typedef CgyyReservationExecutor =
    Future<ActionResult> Function(CgyySubmitInput input);

/// 图书续借启动回调；确认、防重入和直接提交由壳层与按钮共同完成。
typedef LibraryLoanRenewStarter =
    Future<ActionResult?> Function(LibraryLoanRenewRequest request);

/// 图书续借直接写入回调。
typedef LibraryLoanRenewExecutor =
    Future<ActionResult> Function(LibraryLoanRenewRequest request);

/// 杭州空间预约界面回调：取验证码只读；预约与取消直接调用提交动作。
final class HangzhouCgyyWriteCallbacks {
  const HangzhouCgyyWriteCallbacks({
    required this.loadCaptcha,
    required this.submit,
    required this.cancel,
  });

  final Future<HangzhouCgyyCaptcha> Function() loadCaptcha;
  final Future<void> Function(HangzhouCgyySubmitInput input) submit;

  /// 取消；原因由触发取消的界面先向用户收集。
  final Future<void> Function(HangzhouCgyyCancelAction action, String reason)
  cancel;
}

/// 宿主提供的杭州空间预约能力；整体为 null 表示当前不可用。
final class HangzhouCgyyShellCallbacks {
  const HangzhouCgyyShellCallbacks({
    required this.loadCaptcha,
    required this.submit,
    required this.cancel,
  });

  final Future<HangzhouCgyyCaptcha> Function() loadCaptcha;
  final HangzhouCgyyReservationExecutor submit;
  final HangzhouCgyyCancelExecutor cancel;

  /// 接到主壳直接写入管线 [run]；管线处理重入与反馈提示。
  HangzhouCgyyWriteCallbacks callbacks(UiShellDirectWrite run) =>
      HangzhouCgyyWriteCallbacks(
        loadCaptcha: loadCaptcha,
        submit: (input) async {
          await run(
            action: () => submit(input),
            failureMessage: '预约失败，请换一张验证码后重试',
            operation: WriteOperation.hangzhouCgyySubmitReservation,
            awaitCompletion: false,
          );
        },
        cancel: (action, reason) async {
          await run(
            action: () => cancel(action, reason),
            failureMessage: '取消失败，请刷新后重试',
            operation: action.operation,
          );
        },
      );
}

/// 主壳直接写入管线（`_runDirectWrite`）的形状。
typedef UiShellDirectWrite =
    Future<ActionResult?> Function({
      required Future<ActionResult> Function() action,
      required String failureMessage,
      required WriteOperation operation,
      Future<bool> Function()? confirmFirst,
      bool showResult,
      bool awaitCompletion,
    });

/// 杭州空间预约直接写入回调。
typedef HangzhouCgyyReservationExecutor =
    Future<ActionResult> Function(HangzhouCgyySubmitInput input);

/// 杭州预约取消直接写入回调；原因由用户在确认框中填写。
typedef HangzhouCgyyCancelExecutor =
    Future<ActionResult> Function(
      HangzhouCgyyCancelAction action,
      String reason,
    );
