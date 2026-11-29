import 'home_shell_harness.dart';
import 'package:ubaa_ui/src/features/agenda/format.dart' show AgendaAccess;
import 'package:ubaa_ui/src/features/coursework/signin_qr_sheet.dart'
    show SigninQrImageSaver;
import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 测试只组合真实应用协调器，不复制生产写入状态机。
Widget coordinatedShell({
  required UserSummary? user,
  required Map<FeatureId, FeatureSnapshot> snapshots,
  required RoutePolicy routePolicy,
  required Future<void> Function() onRefresh,
  required Future<void> Function(FeatureId) onRetryFeature,
  required Future<void> Function() onLogout,
  required Future<void> Function() onLogoutAndClearAccount,
  required ValueChanged<RoutePolicy> onRoutePolicyChanged,
  UiDestination initialDestination = UiDestination.home,
  AgendaAccess agenda = const AgendaAccess(),
  Future<FeatureResult> Function(HomeSupplement, bool)? onLoadHomeSupplement,
  List<ConnectionMode> activeRoutes = const <ConnectionMode>[],
  Future<void> Function(FeatureId, FeatureQuery)? onFeatureQuery,
  Future<WriteIntent> Function(WriteOperation, int)? onPrepareBykcWrite,
  BykcSignPreparer? onPrepareBykcSignWrite,
  ValueChanged<WriteOperation>? onWritePrepareAttempt,
  SigninCourseQrFetcher? onFetchSigninQr,
  SigninQrImageSaver? onSaveSigninQr,
  SigninStatusChecker? onCheckSigninStatus,
  CgyyCancelPreparer? onPrepareCgyyCancelWrite,
  LibbookReservePreparer? onPrepareLibbookReserveWrite,
  LibbookCancelPreparer? onPrepareLibbookCancelWrite,
  CgyyReservationPreparer? onPrepareCgyySubmitWrite,
  EvaluationSubmitPreparer? onPrepareEvaluationWrite,
  YgdkSubmitPreparer? onPrepareYgdkSubmitWrite,
  YgdkPhotoPicker? onPickYgdkPhoto,
  YgdkPhotoPicker? onCaptureYgdkPhoto,
  WriteIntentDiscarder? onDiscardWriteIntent,
  Future<WriteCommitResult> Function(String)? onCommitWrite,
  WriteSuccessHandler? onWriteSuccess,
  CgyyReceiptVerifier? onVerifyCgyyReceipt,
  CgyyCancellationVerifier? onVerifyCgyyCancellation,
  EvaluationSubmissionRefresher? onRefreshEvaluationAfterWrite,
  YgdkSubmissionRefresher? onRefreshYgdkAfterWrite,
  Key? key,
}) => _WriteHarness(
  key: key,
  loadSupplement: onLoadHomeSupplement,
  onWritePrepareAttempt: onWritePrepareAttempt,
  onWriteSuccess: onWriteSuccess,
  onVerifyCgyyReceipt: onVerifyCgyyReceipt,
  onVerifyCgyyCancellation: onVerifyCgyyCancellation,
  onRefreshEvaluationAfterWrite: onRefreshEvaluationAfterWrite,
  shell: UbaaMainShell(
    user: user,
    snapshots: snapshots,
    routePolicy: routePolicy,
    onRefresh: onRefresh,
    onRetryFeature: onRetryFeature,
    onLogout: onLogout,
    onLogoutAndClearAccount: onLogoutAndClearAccount,
    onRoutePolicyChanged: onRoutePolicyChanged,
    initialDestination: initialDestination,
    agenda: agenda,
    activeRoutes: activeRoutes,
    onLoadCgyyPurposes: (_) async => const FeatureResult.success(
      details: [
        FeatureDetail(
          title: '合成用途',
          presentation: CgyyPurposePresentation(
            key: 2,
            name: '合成用途',
            isStaticFallback: false,
          ),
        ),
      ],
    ),
    onFeatureQuery: onFeatureQuery,
    onPrepareBykcWrite: onPrepareBykcWrite,
    onPrepareBykcSignWrite: onPrepareBykcSignWrite,
    onFetchSigninQr: onFetchSigninQr,
    onSaveSigninQr: onSaveSigninQr,
    onCheckSigninStatus: onCheckSigninStatus,
    onPrepareCgyyCancelWrite: onPrepareCgyyCancelWrite,
    onPrepareLibbookReserveWrite: onPrepareLibbookReserveWrite,
    onPrepareLibbookCancelWrite: onPrepareLibbookCancelWrite,
    onPrepareCgyySubmitWrite: onPrepareCgyySubmitWrite,
    onPrepareEvaluationWrite: onPrepareEvaluationWrite,
    onPrepareYgdkSubmitWrite: onPrepareYgdkSubmitWrite,
    onPickYgdkPhoto: onPickYgdkPhoto,
    onCaptureYgdkPhoto: onCaptureYgdkPhoto,
    onDiscardWriteIntent: onDiscardWriteIntent,
    onCommitWrite: onCommitWrite,
    onRefreshYgdkAfterWrite: onRefreshYgdkAfterWrite,
  ),
);

class _WriteHarness extends StatefulWidget {
  const _WriteHarness({
    required this.shell,
    this.onWriteSuccess,
    this.onVerifyCgyyReceipt,
    this.onVerifyCgyyCancellation,
    this.onRefreshEvaluationAfterWrite,
    this.loadSupplement,
    this.onWritePrepareAttempt,
    super.key,
  });
  final Future<FeatureResult> Function(HomeSupplement, bool)? loadSupplement;
  final ValueChanged<WriteOperation>? onWritePrepareAttempt;

  final WriteSuccessHandler? onWriteSuccess;
  final CgyyReceiptVerifier? onVerifyCgyyReceipt;
  final CgyyCancellationVerifier? onVerifyCgyyCancellation;
  final EvaluationSubmissionRefresher? onRefreshEvaluationAfterWrite;
  final UbaaMainShell shell;

  @override
  State<_WriteHarness> createState() => _WriteHarnessState();
}

class _WriteHarnessState extends State<_WriteHarness> {
  late final WriteCoordinator _coordinator;

  @override
  void initState() {
    super.initState();
    _coordinator = WriteCoordinator(
      commit: (intentId) async {
        final commit = widget.shell.onCommitWrite;
        if (commit == null) {
          throw const BackendException(UbaaErrorCode.unsupported);
        }
        return commit(intentId);
      },
      discard: (intentId) async {
        final discard = widget.shell.onDiscardWriteIntent;
        if (discard == null) {
          throw const BackendException(UbaaErrorCode.unsupported);
        }
        await discard(intentId);
      },
      receiptVerifier: _HarnessReceiptVerifier(() => widget),
    );
  }

  @override
  void dispose() {
    _coordinator.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _coordinator,
    builder: (context, _) {
      final shell = widget.shell;
      return HomeShellHarness(
        loadSupplement: widget.loadSupplement,
        child: UbaaMainShell(
          user: shell.user,
          snapshots: shell.snapshots,
          routePolicy: shell.routePolicy,
          appService: shell.appService,
          appNotices: shell.appNotices,
          onRefresh: shell.onRefresh,
          onRetryFeature: shell.onRetryFeature,
          onLogout: shell.onLogout,
          onLogoutAndClearAccount: shell.onLogoutAndClearAccount,
          onRoutePolicyChanged: shell.onRoutePolicyChanged,
          initialDestination: shell.initialDestination,
          agenda: shell.agenda,
          activeRoutes: shell.activeRoutes,
          writeState: _coordinator.state,
          onRunWritePrepare: (prepare, {required expectedOperation}) {
            widget.onWritePrepareAttempt?.call(expectedOperation);
            return _coordinator.prepareForUi(
              prepare,
              expectedOperation: expectedOperation,
            );
          },
          onCancelWrite: _coordinator.cancelForUi,
          onConfirmWrite: _coordinator.confirmForUi,
          onLoadCgyyPurposes: shell.onLoadCgyyPurposes,
          onFeatureQuery: shell.onFeatureQuery,
          onPrepareBykcWrite: shell.onPrepareBykcWrite,
          onPrepareBykcSignWrite: shell.onPrepareBykcSignWrite,
          onFetchSigninQr: shell.onFetchSigninQr,
          onSaveSigninQr: shell.onSaveSigninQr,
          onCheckSigninStatus: shell.onCheckSigninStatus,
          onPrepareCgyyCancelWrite: shell.onPrepareCgyyCancelWrite,
          onPrepareLibbookReserveWrite: shell.onPrepareLibbookReserveWrite,
          onPrepareLibbookCancelWrite: shell.onPrepareLibbookCancelWrite,
          onPrepareCgyySubmitWrite: shell.onPrepareCgyySubmitWrite,
          onPrepareEvaluationWrite: shell.onPrepareEvaluationWrite,
          onPrepareYgdkSubmitWrite: shell.onPrepareYgdkSubmitWrite,
          onPickYgdkPhoto: shell.onPickYgdkPhoto,
          onCaptureYgdkPhoto: shell.onCaptureYgdkPhoto,
          onDiscardWriteIntent: shell.onDiscardWriteIntent,
          onCommitWrite: shell.onCommitWrite,
          onRefreshYgdkAfterWrite: shell.onRefreshYgdkAfterWrite,
        ),
      );
    },
  );
}

/// 回调能力可以随父 widget 更新；保留 null，避免虚报已经尝试回读。
class _HarnessReceiptVerifier extends WriteReceiptVerifier {
  const _HarnessReceiptVerifier(this.harness);

  final _WriteHarness Function() harness;

  @override
  WriteSuccessHandler? get refreshAfterWrite => harness().onWriteSuccess;

  @override
  CgyyReceiptVerifier? get verifyCgyyReceipt => harness().onVerifyCgyyReceipt;

  @override
  CgyyCancellationVerifier? get verifyCgyyCancellation =>
      harness().onVerifyCgyyCancellation;

  @override
  YgdkSubmissionRefresher? get refreshYgdkAfterWrite =>
      harness().shell.onRefreshYgdkAfterWrite;

  @override
  EvaluationSubmissionRefresher? get refreshEvaluationAfterWrite =>
      harness().onRefreshEvaluationAfterWrite;
}
