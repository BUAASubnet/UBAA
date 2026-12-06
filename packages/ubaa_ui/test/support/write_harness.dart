import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import 'home_shell_harness.dart';

/// 直接写入场景夹具：将生产主壳接到可记录的直接 [ActionResult] 写入回调。
Widget coordinatedShell({
  required UserSummary? user,
  required Map<FeatureId, FeatureSnapshot> snapshots,
  required Future<void> Function() onRefresh,
  required Future<void> Function(FeatureId) onRetryFeature,
  required Future<void> Function() onLogout,
  required Future<void> Function() onLogoutAndClearAccount,
  UiDestination initialDestination = UiDestination.home,
  AgendaAccess agenda = const AgendaAccess(),
  Future<FeatureResult> Function(HomeSupplement, bool)? onLoadHomeSupplement,
  Future<void> Function(FeatureId, FeatureQuery)? onFeatureQuery,
  Future<ActionResult> Function(WriteOperation, int)? onBykcCourseAction,
  BykcSignExecutor? onBykcSign,
  SigninCourseQrFetcher? onFetchSigninQr,
  SigninQrImageSaver? onSaveSigninQr,
  SigninStatusChecker? onCheckSigninStatus,
  SigninScanRunner? onScanSignin,
  CgyyCancelExecutor? onCancelCgyy,
  CgyyReservationExecutor? onSubmitCgyy,
  LibbookReserveExecutor? onReserveLibbook,
  LibbookCancelExecutor? onCancelLibbook,
  EvaluationSubmitExecutor? onSubmitEvaluation,
  YgdkSubmitExecutor? onSubmitYgdk,
  YgdkPhotoPicker? onPickYgdkPhoto,
  YgdkPhotoPicker? onCaptureYgdkPhoto,
  LibraryLoanRenewExecutor? onLibraryLoanRenew,
  Future<ActionResult> Function(BhpanMutation)? onBhpanWrite,
  Future<void> Function(WriteOperation, FeatureQuery?)? onWriteCompleted,
  bool writeEnabled = true,
  Key? key,
}) => HomeShellHarness(
  key: key,
  loadSupplement: onLoadHomeSupplement,
  fixture: ShellFixture(
    user: user,
    snapshots: snapshots,
    onRefresh: onRefresh,
    onRetryFeature: onRetryFeature,
    onLogout: onLogout,
    onLogoutAndClearAccount: onLogoutAndClearAccount,
    initialDestination: initialDestination,
    agenda: agenda,
    writeEnabled: writeEnabled,
    onBhpanWrite: onBhpanWrite,
    onWriteCompleted: onWriteCompleted,
    cgyyAccess: CgyyDetailAccess(
      loadPurposes: (_) async => const FeatureResult.success(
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
      cancel: onCancelCgyy,
      submit: onSubmitCgyy,
    ),
    onFeatureQuery: onFeatureQuery,
    onBykcCourseAction: onBykcCourseAction,
    onBykcSign: onBykcSign,
    signinAccess: SigninDetailAccess(
      fetchQr: onFetchSigninQr,
      saveQr: onSaveSigninQr,
      checkStatus: onCheckSigninStatus,
      scan: onScanSignin,
    ),
    libbookAccess: LibbookDetailAccess(
      reserve: onReserveLibbook,
      cancel: onCancelLibbook,
    ),
    evaluationAccess: EvaluationDetailAccess(submit: onSubmitEvaluation),
    ygdkAccess: YgdkDetailAccess(
      submit: onSubmitYgdk,
      pickPhoto: onPickYgdkPhoto,
      capturePhoto: onCaptureYgdkPhoto,
    ),
    onLibraryLoanRenew: onLibraryLoanRenew,
  ),
);
