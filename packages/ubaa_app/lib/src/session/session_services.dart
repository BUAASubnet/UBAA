import 'dart:typed_data';

import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart'
    show DiagnosticOperation, LocalDiagnostics;
import 'package:ubaa_app/telemetry.dart' show TelemetryOutcome;

import '../host/coordinators/telemetry_recorder.dart';
import '../bridge/bridge_adapter.dart';
import '../bridge/bridge_exceptions.dart';
import '../controller/diagnostic_calls.dart';

/// 同一账号代次内保持服务对象稳定，旧页面回调不能给新账号写记录。
final class SessionServices {
  SessionServices(
    this.client,
    this.log,
    this.current,
    this.report,
    this.trackWrite, [
    this.telemetry,
  ]);
  final HostTelemetryRecorder? telemetry;
  final Future<T> Function<T>(Future<T>) trackWrite;
  final BridgeSessionClient client;
  final LocalDiagnostics log;
  final bool Function() current;
  final void Function(UiError) report;
  late final ihome = switch (client.ihome) {
    final service? => _Ihome(this, service),
    null => null,
  };
  late final mail = switch (client.mail) {
    final service? => _Mail(this, service),
    null => null,
  };
  late final repair = switch (client.repair) {
    final service? => _Repair(this, service),
    null => null,
  };
  late final cloudPrint = switch (client.cloudPrint) {
    final service? => _Print(this, service),
    null => null,
  };
  late final bhpan = switch (client.bhpan) {
    final service? => _Pan(this, service),
    null => null,
  };
  late final classroom = switch (client.classroom) {
    final service? => _Classroom(this, service),
    null => null,
  };
  late final files = switch (client.spocFiles) {
    final service? => _Files(this, service),
    null => null,
  };

  Future<T> write<T>(DiagnosticOperation op, Future<T> Function() call) =>
      trackWrite(run(op, call, write: true));

  Future<T> run<T>(
    DiagnosticOperation op,
    Future<T> Function() call, {
    bool write = false,
    bool cacheOnly = false,
  }) async {
    if (!current()) {
      throw const BackendException(UbaaErrorCode.operationConflict);
    }
    final feature = op.serviceFeature;
    final timer = Stopwatch()..start();
    try {
      final result = await call();
      final elapsed = timer.elapsed;
      if (current() && write) {
        if (result is List<UiError?>) {
          if (result.isNotEmpty) {
            telemetry?.write(
              feature,
              elapsed: elapsed,
              error: result.nonNulls.firstOrNull,
            );
          }
        } else if (result is MailSendOutcome) {
          if (result.status == MailSendStatus.outcomeUnknown) {
            telemetry?.write(
              feature,
              route: ConnectionMode.direct,
              elapsed: elapsed,
              error: const UiError(
                code: UbaaErrorCode.outcomeUnknown,
                kind: UbaaErrorKind.upstream,
                title: '发送结果未知',
                message: '邮件发送结果未知',
                resolvedRoute: ConnectionMode.direct,
              ),
            );
          } else {
            telemetry?.write(
              feature,
              route: ConnectionMode.direct,
              elapsed: elapsed,
            );
          }
        } else if (result is MailTrashOutcome) {
          if (result.status == MailTrashStatus.moved) {
            telemetry?.write(
              feature,
              route: ConnectionMode.direct,
              elapsed: elapsed,
            );
          } else {
            telemetry?.write(
              feature,
              route: ConnectionMode.direct,
              elapsed: elapsed,
              error: UiError(
                code: result.status == MailTrashStatus.partialOrUnknown
                    ? UbaaErrorCode.outcomeUnknown
                    : UbaaErrorCode.upstreamUnavailable,
                kind: UbaaErrorKind.upstream,
                title: '移至回收站未完成',
                message: '移至回收站未完成',
                resolvedRoute: ConnectionMode.direct,
              ),
            );
          }
        } else {
          telemetry?.write(
            feature,
            route: result is ReadMetadata ? result.resolvedRoute : null,
            elapsed: elapsed,
          );
        }
      } else if (current() && cacheOnly) {
        telemetry?.cacheRead(
          feature,
          result: HostTelemetryRecorder.classifyCacheRead(result),
        );
      } else if (current()) {
        telemetry?.serviceRead(op, elapsed, data: result);
      }
      if ((op == DiagnosticOperation.cloudPrintUpload ||
              op == DiagnosticOperation.cloudPrintDelete) &&
          current() &&
          result is List<UiError?>) {
        return [
              for (final (index, error) in result.indexed)
                if (error == null)
                  null
                else
                  log.record(
                    operation: op,
                    error: error,
                    cause: error,
                    stackTrace: StackTrace.current,
                    fileIndex: index + 1,
                    latency: timer.elapsed,
                  ),
            ]
            as T;
      }
      if (current() && result is ReadMetadata && result.partialError != null) {
        final recorded = log.record(
          operation: op,
          error: result.partialError!,
          cause: result.partialError!,
          stackTrace: StackTrace.current,
          latency: timer.elapsed,
        );
        return result.withPartialError(recorded) as T;
      }
      return result;
    } on Object catch (error, stack) {
      if (!current()) rethrow;
      final elapsed = timer.elapsed;
      final issue = log.capture(op, error, stack, elapsed: elapsed);
      if (write) {
        telemetry?.write(
          feature,
          elapsed: elapsed,
          error: issue,
          cause: error,
          stack: stack,
        );
      } else if (cacheOnly) {
        telemetry?.cacheRead(feature, result: TelemetryOutcome.failure);
      } else {
        telemetry?.serviceRead(
          op,
          elapsed,
          error: issue,
          cause: error,
          stack: stack,
        );
      }
      report(issue);
      Error.throwWithStackTrace(issue, stack);
    }
  }
}

final class _Ihome implements IhomeService {
  _Ihome(this.scope, this.service);
  final SessionServices scope;
  final IhomeService service;
  @override
  Future<ReadResult<IhomePage>> page(IhomeQuery query) =>
      scope.run(DiagnosticOperation.ihomeList, () => service.page(query));
  @override
  Future<ReadResult<IhomeAppeal>> detail(int id, {bool mine = false}) =>
      scope.run(
        DiagnosticOperation.ihomeDetail,
        () => service.detail(id, mine: mine),
      );
  @override
  Future<ReadResult<IhomeConfig>> config() =>
      scope.run(DiagnosticOperation.ihomeConfig, service.config);
  @override
  Future<ReadResult<List<IhomeNotice>>> notices() =>
      scope.run(DiagnosticOperation.ihomeNotices, service.notices);
  @override
  Future<ReadResult<IhomeNotice>> notice(int id) =>
      scope.run(DiagnosticOperation.ihomeNotice, () => service.notice(id));
  @override
  Future<ReadResult<void>> acceptAgreement() =>
      scope.write(DiagnosticOperation.ihomeAgree, service.acceptAgreement);
  @override
  Future<ReadResult<IhomeAppeal>> setReaction(
    int id,
    IhomeReaction reaction,
    bool enabled,
    ConnectionMode expectedRoute,
  ) => scope.write(
    DiagnosticOperation.ihomeReaction,
    () => service.setReaction(id, reaction, enabled, expectedRoute),
  );
  @override
  Future<ReadResult<void>> createAppeal(
    IhomeCreateAppealRequest request,
    ConnectionMode expectedRoute,
  ) => scope.write(
    DiagnosticOperation.ihomeCreate,
    () => service.createAppeal(request, expectedRoute),
  );
  @override
  Future<ReadResult<IhomePendingEvaluationDepartment?>>
  waitEvaluationDepartment(int appealId) => scope.run(
    DiagnosticOperation.ihomeWaitEvaluation,
    () => service.waitEvaluationDepartment(appealId),
  );
  @override
  Future<ReadResult<IhomePendingEvaluationDepartment?>> submitEvaluation(
    IhomeSubmitEvaluationRequest request,
    ConnectionMode expectedRoute,
  ) => scope.write(
    DiagnosticOperation.ihomeEvaluate,
    () => service.submitEvaluation(request, expectedRoute),
  );
}

final class _Print implements CloudPrintService {
  _Print(this.scope, this.service);
  final SessionServices scope;
  final CloudPrintService service;
  @override
  bool get isCurrent => scope.current() && service.isCurrent;
  @override
  Future<List<PrintDocument>> documents({required bool scans}) => scope.run(
    DiagnosticOperation.cloudPrintDocuments,
    () => service.documents(scans: scans),
  );
  @override
  Future<Uint8List> preview(String id, int page) => scope.run(
    DiagnosticOperation.cloudPrintPreview,
    () => service.preview(id, page),
  );
  @override
  Future<Uint8List> scan(String id) =>
      scope.run(DiagnosticOperation.cloudPrintScan, () => service.scan(id));
  @override
  Future<void> scanToFile(String id, String outputPath) => scope.run(
    DiagnosticOperation.cloudPrintScan,
    () => service.scanToFile(id, outputPath),
  );
  @override
  Future<Uint8List> scanPdf(List<String> ids) => scope.run(
    DiagnosticOperation.cloudPrintScanPdf,
    () => service.scanPdf(ids),
  );
  @override
  Future<void> scanPdfToFile(List<String> ids, String outputPath) => scope.run(
    DiagnosticOperation.cloudPrintScanPdf,
    () => service.scanPdfToFile(ids, outputPath),
  );
  @override
  Future<List<UiError?>> upload(
    List<PrintSource> sources,
    PrintOptions options,
  ) => scope.write(
    DiagnosticOperation.cloudPrintUpload,
    () => service.upload(sources, options),
  );
  @override
  Future<List<UiError?>> delete(List<String> ids, {required bool scans}) =>
      scope.write(
        DiagnosticOperation.cloudPrintDelete,
        () => service.delete(ids, scans: scans),
      );
  @override
  Future<List<PrintStation>> stations() =>
      scope.run(DiagnosticOperation.cloudPrintStations, service.stations);
  @override
  Future<PrintRecords> records(
    DateTime begin,
    DateTime end,
    PrintRecordKind kind,
    int page,
  ) => scope.run(
    DiagnosticOperation.cloudPrintRecords,
    () => service.records(begin, end, kind, page),
  );
}

final class _Pan implements BhpanService {
  _Pan(this.scope, this.service);
  final SessionServices scope;
  final BhpanService service;
  @override
  Future<BhpanDownloadReceipt> download(
    List<String> handles,
    String name,
    String path,
    bool overwrite,
    BhpanTransferTask transfer,
  ) => scope.run(
    DiagnosticOperation.bhpanDownload,
    () => service.download(handles, name, path, overwrite, transfer),
  );
  @override
  Future<BhpanDownloadPreparation> downloadPreparation(
    List<String> handles,
    String name,
  ) => scope.run(
    DiagnosticOperation.bhpanDownloadPreparation,
    () => service.downloadPreparation(handles, name),
  );
  @override
  BhpanTransferTask createTransfer() => service.createTransfer();
  @override
  Future<BhpanCapabilities> capabilities() =>
      scope.run(DiagnosticOperation.bhpanCapabilities, service.capabilities);
  @override
  Future<void> login() =>
      scope.run(DiagnosticOperation.bhpanLogin, service.login);
  @override
  Future<void> recoverAuth() =>
      scope.run(DiagnosticOperation.bhpanLogin, service.recoverAuth);
  @override
  Future<ReadResult<BhpanPage>> read(BhpanRead query) =>
      scope.run(DiagnosticOperation.bhpanList, () => service.read(query));
  @override
  Future<BhpanSize> size(String item) =>
      scope.run(DiagnosticOperation.bhpanSize, () => service.size(item));
  @override
  Future<String> suggestName(String parent, String name) => scope.run(
    DiagnosticOperation.bhpanSuggestName,
    () => service.suggestName(parent, name),
  );
  @override
  Future<List<BhpanShare>> shares({String? item}) => scope.run(
    DiagnosticOperation.bhpanShares,
    () => service.shares(item: item),
  );
  @override
  Future<BhpanShareDelivery> shareDelivery(String share) => scope.run(
    DiagnosticOperation.bhpanShareLink,
    () => service.shareDelivery(share),
  );
  @override
  Future<BhpanReceipt> execute(BhpanMutation request) => scope.write(
    DiagnosticOperation.bhpanWrite,
    () => service.execute(request),
  );
  @override
  Future<BhpanQuota> quota() =>
      scope.run(DiagnosticOperation.bhpanSize, service.quota);
  @override
  Future<BhpanQuota> docLibQuota(String rootHandle) => scope.run(
    DiagnosticOperation.bhpanSize,
    () => service.docLibQuota(rootHandle),
  );
  @override
  Future<BhpanRecycleRetention> recycleRetention() =>
      scope.run(DiagnosticOperation.bhpanList, service.recycleRetention);
  @override
  Future<BhpanRecycleListPage> recycleListPage(int start, int limit) =>
      scope.run(
        DiagnosticOperation.bhpanList,
        () => service.recycleListPage(start, limit),
      );
  @override
  Future<BhpanSearchResult> search(
    String keyword, {
    String? scopeFolder,
    int start = 0,
    int rows = 50,
  }) => scope.run(
    DiagnosticOperation.bhpanList,
    () => service.search(
      keyword,
      scopeFolder: scopeFolder,
      start: start,
      rows: rows,
    ),
  );
  @override
  Future<List<BhpanFileRevision>> fileRevisions(String fileHandle) => scope.run(
    DiagnosticOperation.bhpanList,
    () => service.fileRevisions(fileHandle),
  );
  @override
  Future<BhpanDownloadReceipt> downloadRevision({
    required String fileHandle,
    required String rev,
    required String destPath,
    required bool overwrite,
    required BhpanTransferTask transfer,
  }) => scope.run(
    DiagnosticOperation.bhpanDownload,
    () => service.downloadRevision(
      fileHandle: fileHandle,
      rev: rev,
      destPath: destPath,
      overwrite: overwrite,
      transfer: transfer,
    ),
  );
  @override
  Future<BhpanReceipt> uploadWithPolicy({
    required String parent,
    required String path,
    required String name,
    required BhpanDupPolicy policy,
    BhpanTransferTask? transfer,
  }) => scope.write(
    DiagnosticOperation.bhpanWrite,
    () => service.uploadWithPolicy(
      parent: parent,
      path: path,
      name: name,
      policy: policy,
      transfer: transfer,
    ),
  );
  @override
  Future<BhpanReceipt> restoreWithPolicy(String item, BhpanDupPolicy policy) =>
      scope.write(
        DiagnosticOperation.bhpanWrite,
        () => service.restoreWithPolicy(item, policy),
      );
  @override
  Future<BhpanReceipt> restoreRevision(String item, String rev) => scope.write(
    DiagnosticOperation.bhpanWrite,
    () => service.restoreRevision(item, rev),
  );
}

final class _Files implements SpocFilesService {
  _Files(this.scope, this.service);
  final SessionServices scope;
  final SpocFilesService service;
  @override
  Future<ReadResult<List<SpocCourse>>> courses() =>
      scope.run(DiagnosticOperation.spocCourses, service.courses);
  @override
  Future<ReadResult<List<SpocCourseFile>>> courseFiles(
    String courseId, {
    String? folderId,
  }) => scope.run(
    DiagnosticOperation.spocFiles,
    () => service.courseFiles(courseId, folderId: folderId),
  );
  @override
  Future<ReadResult<SpocDownloadReceipt>> downloadAssignmentFile(
    SpocSubmittedFile file,
    String destPath,
  ) => scope.run(
    DiagnosticOperation.spocDownload,
    () => service.downloadAssignmentFile(file, destPath),
  );
  @override
  Future<ReadResult<SpocDownloadReceipt>> downloadCourseFile(
    SpocCourseFile file,
    String destPath,
  ) => scope.run(
    DiagnosticOperation.spocDownload,
    () => service.downloadCourseFile(file, destPath),
  );
  @override
  Future<ReadResult<SpocDownloadReceipt>> downloadCourseZip(
    List<String> ids,
    String destPath,
    SpocZipTransfer onTransfer,
  ) => scope.run(
    DiagnosticOperation.spocDownload,
    () => service.downloadCourseZip(ids, destPath, onTransfer),
  );
}

final class _Classroom implements ClassroomService {
  _Classroom(this.scope, this.service);
  final SessionServices scope;
  final ClassroomService service;
  @override
  Future<ReadResult<ClassroomCatalog>> catalog(String kcid) => scope.run(
    DiagnosticOperation.classroomCatalog,
    () => service.catalog(kcid),
  );
  @override
  Future<ReadResult<ClassroomSession>> session(String courseId, String subId) =>
      scope.run(
        DiagnosticOperation.classroomPlayback,
        () => service.session(courseId, subId),
      );
  @override
  Future<ReadResult<ClassroomTranscript>> transcript(
    String subId,
    String resourceGuid,
  ) => scope.run(
    DiagnosticOperation.classroomTranscript,
    () => service.transcript(subId, resourceGuid),
  );
  @override
  Future<ReadResult<ClassroomSummary>> summary(
    String subId,
    String resourceGuid,
  ) => scope.run(
    DiagnosticOperation.classroomSummary,
    () => service.summary(subId, resourceGuid),
  );
  @override
  Future<ReadResult<ClassroomSlides>> slides(
    String courseId,
    String subId,
    String resourceGuid,
  ) => scope.run(
    DiagnosticOperation.classroomSlides,
    () => service.slides(courseId, subId, resourceGuid),
  );
}

final class _Repair implements RepairService {
  _Repair(this.scope, this.service);
  final SessionServices scope;
  final RepairService service;
  @override
  Future<ReadResult<RepairPage>> list(RepairListQuery query) =>
      scope.run(DiagnosticOperation.repairList, () => service.list(query));
  @override
  Future<ReadResult<RepairDetail>> detail(
    RepairListQuery query, {
    required String billId,
    required String billNo,
  }) => scope.run(
    DiagnosticOperation.repairDetail,
    () => service.detail(query, billId: billId, billNo: billNo),
  );
  @override
  Future<ReadResult<RepairImage>> photo(
    RepairListQuery query, {
    required String billId,
    required String billNo,
    required String fileId,
  }) => scope.run(
    DiagnosticOperation.repairPhoto,
    () => service.photo(query, billId: billId, billNo: billNo, fileId: fileId),
  );
  @override
  Future<ReadResult<List<RepairOption>>> campuses() =>
      scope.run(DiagnosticOperation.repairCampuses, service.campuses);
  @override
  Future<ReadResult<List<RepairOption>>> communities(String orgId) => scope.run(
    DiagnosticOperation.repairCommunities,
    () => service.communities(orgId),
  );
  @override
  Future<ReadResult<List<RepairOption>>> buildings(
    String orgId,
    String communityId,
  ) => scope.run(
    DiagnosticOperation.repairBuildings,
    () => service.buildings(orgId, communityId),
  );
  @override
  Future<ReadResult<RepairRequestForm>> requestForm() =>
      scope.run(DiagnosticOperation.repairRequestForm, service.requestForm);
  @override
  Future<ReadResult<RepairAppointmentForm>> appointmentForm() =>
      scope.run(DiagnosticOperation.repairRepairForm, service.appointmentForm);
  @override
  Future<ReadResult<RepairReviewView>> review(
    RepairListQuery query,
    RepairReviewTarget target,
  ) => scope.run(
    DiagnosticOperation.repairReview,
    () => service.review(query, target),
  );
  @override
  Future<ReadResult<RepairCreated>> create(
    RepairCreateInput input,
    ConnectionMode expectedRoute,
  ) => scope.write(
    DiagnosticOperation.repairCreate,
    () => service.create(input, expectedRoute),
  );
  @override
  Future<ReadResult<RepairReviewView>> reviewSubmit(
    RepairListQuery query,
    RepairReviewInput input,
    ConnectionMode expectedRoute,
  ) => scope.write(
    DiagnosticOperation.repairReviewSubmit,
    () => service.reviewSubmit(query, input, expectedRoute),
  );
}

final class _Mail implements MailService {
  _Mail(this.scope, this.service);
  final SessionServices scope;
  final MailService service;

  @override
  Future<MailBindingStatus> bindingStatus() =>
      scope.run(DiagnosticOperation.mailBind, service.bindingStatus);

  @override
  Future<MailBindingStatus> setCredential({
    required String email,
    required String password,
    List<String> aliases = const [],
  }) => scope.run(
    DiagnosticOperation.mailBind,
    () => service.setCredential(
      email: email,
      password: password,
      aliases: aliases,
    ),
  );

  @override
  Future<MailBindingStatus> verifyAndBind({
    required String email,
    required String password,
  }) => scope.write(
    DiagnosticOperation.mailBind,
    () => service.verifyAndBind(email: email, password: password),
  );

  @override
  Future<MailBindingStatus> addAlias({
    required int bindingEpoch,
    required String alias,
  }) => scope.write(
    DiagnosticOperation.mailBind,
    () => service.addAlias(bindingEpoch: bindingEpoch, alias: alias),
  );

  @override
  Future<MailBindingStatus> removeAlias({
    required int bindingEpoch,
    required String alias,
  }) => scope.write(
    DiagnosticOperation.mailBind,
    () => service.removeAlias(bindingEpoch: bindingEpoch, alias: alias),
  );

  @override
  Future<MailBindingStatus> clearCredential() =>
      scope.run(DiagnosticOperation.mailBind, service.clearCredential);

  @override
  Future<ReadResult<List<MailFolder>>?> cachedFolders(int bindingEpoch) =>
      scope.run(
        DiagnosticOperation.mailFolders,
        () => service.cachedFolders(bindingEpoch),
        cacheOnly: true,
      );

  @override
  Future<ReadResult<List<MailFolder>>> fetchFolders(int bindingEpoch) =>
      scope.run(
        DiagnosticOperation.mailFolders,
        () => service.fetchFolders(bindingEpoch),
      );

  @override
  Future<ReadResult<MailInboxSnapshot>?> cachedList(
    int bindingEpoch,
    MailQuery query,
  ) => scope.run(
    DiagnosticOperation.mailList,
    () => service.cachedList(bindingEpoch, query),
    cacheOnly: true,
  );

  @override
  Future<ReadResult<MailInboxSnapshot>> fetchList(
    int bindingEpoch,
    MailQuery query,
  ) => scope.run(
    DiagnosticOperation.mailList,
    () => service.fetchList(bindingEpoch, query),
  );

  @override
  Future<MailDetail> detail({
    required int bindingEpoch,
    required MailTarget target,
    bool allowLarge = false,
  }) => scope.run(
    DiagnosticOperation.mailDetail,
    () => service.detail(
      bindingEpoch: bindingEpoch,
      target: target,
      allowLarge: allowLarge,
    ),
  );

  @override
  Future<MailReplyTemplate> replyTemplate({
    required int bindingEpoch,
    required MailTarget target,
    bool replyAll = false,
  }) => scope.run(
    DiagnosticOperation.mailDetail,
    () => service.replyTemplate(
      bindingEpoch: bindingEpoch,
      target: target,
      replyAll: replyAll,
    ),
  );

  @override
  Future<void> downloadAttachment({
    required int bindingEpoch,
    required MailTarget target,
    required int index,
    required String path,
  }) => scope.run(
    DiagnosticOperation.mailAttachment,
    () => service.downloadAttachment(
      bindingEpoch: bindingEpoch,
      target: target,
      index: index,
      path: path,
    ),
  );

  @override
  Future<void> setSeen({
    required int bindingEpoch,
    required MailTarget target,
    required bool value,
  }) => scope.write(
    DiagnosticOperation.mailAction,
    () => service.setSeen(
      bindingEpoch: bindingEpoch,
      target: target,
      value: value,
    ),
  );

  @override
  Future<void> setFlagged({
    required int bindingEpoch,
    required MailTarget target,
    required bool value,
  }) => scope.write(
    DiagnosticOperation.mailAction,
    () => service.setFlagged(
      bindingEpoch: bindingEpoch,
      target: target,
      value: value,
    ),
  );

  @override
  Future<MailTrashOutcome> moveToTrash({
    required int bindingEpoch,
    required MailTarget target,
  }) => scope.write(
    DiagnosticOperation.mailAction,
    () => service.moveToTrash(bindingEpoch: bindingEpoch, target: target),
  );

  @override
  Future<MailSendOutcome> send({
    required int bindingEpoch,
    required MailComposeRequest request,
  }) => scope.write(
    DiagnosticOperation.mailSend,
    () => service.send(bindingEpoch: bindingEpoch, request: request),
  );

  @override
  Future<MailDraftSaved> saveDraft({
    required int bindingEpoch,
    required MailComposeRequest request,
  }) => scope.write(
    DiagnosticOperation.mailDraft,
    () => service.saveDraft(bindingEpoch: bindingEpoch, request: request),
  );
}
