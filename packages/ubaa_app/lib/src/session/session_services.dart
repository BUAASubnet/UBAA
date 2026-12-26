import 'dart:typed_data';

import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart'
    show DiagnosticOperation, LocalDiagnostics;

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
    this.trackWrite,
  );
  final Future<T> Function<T>(Future<T>) trackWrite;
  final BridgeSessionClient client;
  final LocalDiagnostics log;
  final bool Function() current;
  final void Function(UiError) report;
  late final ihome = switch (client.ihome) {
    final service? => _Ihome(this, service),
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
      trackWrite(run(op, call));

  Future<T> run<T>(DiagnosticOperation op, Future<T> Function() call) async {
    if (!current()) {
      throw const BackendException(UbaaErrorCode.operationConflict);
    }
    final timer = Stopwatch()..start();
    try {
      final result = await call();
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
      if (op == DiagnosticOperation.dormitoryRead &&
          current() &&
          result is DormitorySnapshot &&
          result.meterError != null) {
        final recorded = log.record(
          operation: op,
          error: result.meterError!,
          cause: result.meterError!,
          stackTrace: StackTrace.current,
          latency: timer.elapsed,
        );
        return result.withMeterError(recorded) as T;
      }
      return result;
    } on Object catch (error, stack) {
      if (!current()) rethrow;
      final issue = log.capture(op, error, stack, elapsed: timer.elapsed);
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
  Future<IhomeResult<IhomePage>> page(IhomeQuery query) =>
      scope.run(DiagnosticOperation.ihomeList, () => service.page(query));
  @override
  Future<IhomeResult<IhomeAppeal>> detail(int id, {bool mine = false}) =>
      scope.run(
        DiagnosticOperation.ihomeDetail,
        () => service.detail(id, mine: mine),
      );
  @override
  Future<IhomeResult<IhomeConfig>> config() =>
      scope.run(DiagnosticOperation.ihomeConfig, service.config);
  @override
  Future<IhomeResult<List<IhomeNotice>>> notices() =>
      scope.run(DiagnosticOperation.ihomeNotices, service.notices);
  @override
  Future<IhomeResult<IhomeNotice>> notice(int id) =>
      scope.run(DiagnosticOperation.ihomeNotice, () => service.notice(id));
  @override
  Future<IhomeResult<IhomeAppeal>> setReaction(
    int id,
    IhomeReaction reaction,
    bool enabled,
    ConnectionMode expectedRoute,
  ) => scope.write(
    DiagnosticOperation.ihomeReaction,
    () => service.setReaction(id, reaction, enabled, expectedRoute),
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
  Future<BhpanPage> read(BhpanRead query) =>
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
}

final class _Files implements SpocFilesService {
  _Files(this.scope, this.service);
  final SessionServices scope;
  final SpocFilesService service;
  @override
  Future<SpocRead<List<SpocCourse>>> courses() =>
      scope.run(DiagnosticOperation.spocCourses, service.courses);
  @override
  Future<SpocRead<List<SpocCourseFile>>> courseFiles(
    String courseId, {
    String? folderId,
  }) => scope.run(
    DiagnosticOperation.spocFiles,
    () => service.courseFiles(courseId, folderId: folderId),
  );
  @override
  Future<SpocRead<SpocDownloadReceipt>> downloadAssignmentFile(
    SpocSubmittedFile file,
    String destPath,
  ) => scope.run(
    DiagnosticOperation.spocDownload,
    () => service.downloadAssignmentFile(file, destPath),
  );
  @override
  Future<SpocRead<SpocDownloadReceipt>> downloadCourseFile(
    SpocCourseFile file,
    String destPath,
  ) => scope.run(
    DiagnosticOperation.spocDownload,
    () => service.downloadCourseFile(file, destPath),
  );
  @override
  Future<SpocRead<SpocDownloadReceipt>> downloadCourseZip(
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
  Future<ClassroomRead<ClassroomCatalog>> catalog(String kcid) => scope.run(
    DiagnosticOperation.classroomCatalog,
    () => service.catalog(kcid),
  );
  @override
  Future<ClassroomRead<ClassroomSession>> session(
    String courseId,
    String subId,
  ) => scope.run(
    DiagnosticOperation.classroomPlayback,
    () => service.session(courseId, subId),
  );
  @override
  Future<ClassroomRead<ClassroomTranscript>> transcript(
    String subId,
    String resourceGuid,
  ) => scope.run(
    DiagnosticOperation.classroomTranscript,
    () => service.transcript(subId, resourceGuid),
  );
  @override
  Future<ClassroomRead<ClassroomSummary>> summary(
    String subId,
    String resourceGuid,
  ) => scope.run(
    DiagnosticOperation.classroomSummary,
    () => service.summary(subId, resourceGuid),
  );
  @override
  Future<ClassroomRead<ClassroomSlides>> slides(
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
  Future<RepairResult<RepairPage>> list(RepairListQuery query) =>
      scope.run(DiagnosticOperation.repairList, () => service.list(query));
  @override
  Future<RepairResult<RepairDetail>> detail(
    RepairListQuery query, {
    required String billId,
    required String billNo,
  }) => scope.run(
    DiagnosticOperation.repairDetail,
    () => service.detail(query, billId: billId, billNo: billNo),
  );
  @override
  Future<RepairResult<RepairImage>> photo(
    RepairListQuery query, {
    required String billId,
    required String billNo,
    required String fileId,
  }) => scope.run(
    DiagnosticOperation.repairPhoto,
    () => service.photo(query, billId: billId, billNo: billNo, fileId: fileId),
  );
  @override
  Future<RepairResult<List<RepairOption>>> campuses() =>
      scope.run(DiagnosticOperation.repairCampuses, service.campuses);
  @override
  Future<RepairResult<List<RepairOption>>> communities(String orgId) =>
      scope.run(
        DiagnosticOperation.repairCommunities,
        () => service.communities(orgId),
      );
  @override
  Future<RepairResult<List<RepairOption>>> buildings(
    String orgId,
    String communityId,
  ) => scope.run(
    DiagnosticOperation.repairBuildings,
    () => service.buildings(orgId, communityId),
  );
  @override
  Future<RepairResult<RepairRequestForm>> requestForm() =>
      scope.run(DiagnosticOperation.repairRequestForm, service.requestForm);
  @override
  Future<RepairResult<RepairAppointmentForm>> appointmentForm() =>
      scope.run(DiagnosticOperation.repairRepairForm, service.appointmentForm);
  @override
  Future<RepairResult<RepairReviewView>> review(
    RepairListQuery query,
    RepairReviewTarget target,
  ) => scope.run(
    DiagnosticOperation.repairReview,
    () => service.review(query, target),
  );
  @override
  Future<RepairResult<RepairCreated>> create(
    RepairCreateInput input,
    ConnectionMode expectedRoute,
  ) => scope.write(
    DiagnosticOperation.repairCreate,
    () => service.create(input, expectedRoute),
  );
  @override
  Future<RepairResult<RepairReviewView>> reviewSubmit(
    RepairListQuery query,
    RepairReviewInput input,
    ConnectionMode expectedRoute,
  ) => scope.write(
    DiagnosticOperation.repairReviewSubmit,
    () => service.reviewSubmit(query, input, expectedRoute),
  );
}
