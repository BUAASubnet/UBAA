import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart' show BhpanFileSaver;

/// 把 SPOC 文件下载到宿主选定的位置，并按平台习惯交付给系统。
///
/// 只包装交付流程：保存位置与移动端打包交给 [BhpanFileSaver]，
/// 下载本身仍由 Core 完成（含大小上限和路径校验）。
final class SpocFilesDelivery {
  const SpocFilesDelivery({required this.service, required this.saver});
  final SpocFilesService service;
  final BhpanFileSaver saver;

  /// 作业附件或本人已提交文件。
  Future<SpocDownloadReceipt?> downloadAssignment(
    SpocSubmittedFile file,
    bool Function() current,
  ) => _save(
    current,
    file.fileName ?? '作业文件',
    (path) => service.downloadAssignmentFile(file, path),
  );

  /// 课件（课程文件）。
  Future<SpocDownloadReceipt?> downloadCourse(
    SpocCourseFile file,
    bool Function() current,
  ) => _save(
    current,
    file.name,
    (path) => service.downloadCourseFile(file, path),
    fallback: '课程文件',
  );

  Future<SpocDownloadReceipt?> downloadCourseZip(
    List<SpocCourseFile> items,
    bool Function() current,
    SpocZipTransfer onTransfer,
  ) async {
    if (items.isEmpty || items.any((item) => !item.batchDownloadAllowed)) {
      throw const UiError(
        code: UbaaErrorCode.invalidInput,
        title: '无法批量下载',
        message: '请选择支持批量下载的课件',
      );
    }
    final ids = [for (final item in items) item.id];
    return _save(
      current,
      '课程文件.zip',
      (path) => service.downloadCourseZip(ids, path, onTransfer),
    );
  }

  Future<SpocDownloadReceipt?> _save(
    bool Function() current,
    String name,
    Future<ReadResult<SpocDownloadReceipt>> Function(String path) run, {
    String fallback = '作业文件',
  }) async {
    if (!current()) return null;
    // 上游文件名只用于建议名，清洗后再交给系统保存面板。
    final destination = await saver.select(
      sanitizeFileName(name, fallback: fallback),
      current,
    );
    if (destination == null) return null;
    var delivered = false;
    try {
      if (!current()) return null;
      final read = await run(destination.path);
      if (!current()) return null;
      await destination.deliver(current);
      delivered = true;
      return read.data;
    } finally {
      if (!delivered) await destination.discard();
    }
  }
}
