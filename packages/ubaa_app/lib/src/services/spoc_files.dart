import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart' show BhpanFileSaver;

/// 把 SPOC 文件下载到宿主选定的位置，并按平台习惯交付给系统。
///
/// 只包装交付流程：保存位置与移动端打包交给 [BhpanFileSaver]，
/// 下载本身仍由 Core 完成（含大小上限和路径校验）。
final class SpocFilesDelivery {
  const SpocFilesDelivery({required this.service, required this.saver});
  final SpocFilesService service;
  final BhpanFileSaver saver;

  /// 作业附件或本人已提交文件。
  Future<SpocDownloadReceipt?> downloadAssignment(SpocSubmittedFile file) =>
      _save(
        file.fileName ?? '作业文件',
        (path) => service.downloadAssignmentFile(file, path),
      );

  /// 课件（课程文件）。
  Future<SpocDownloadReceipt?> downloadCourse(SpocCourseFile file) =>
      _save(file.name, (path) => service.downloadCourseFile(file, path));

  Future<SpocDownloadReceipt?> _save(
    String name,
    Future<SpocRead<SpocDownloadReceipt>> Function(String path) run,
  ) async {
    // 上游文件名只用于建议名，去掉分隔符后再交给系统保存面板。
    final suggested = name.replaceAll(RegExp(r'[\\/\r\n]'), '_').trim();
    final destination = await saver.select(
      suggested.isEmpty ? '作业文件' : suggested,
      () => true,
    );
    if (destination == null) return null;
    try {
      final read = await run(destination.path);
      await destination.deliver(() => true);
      return read.data;
    } on Object {
      // 桌面目标的选择是空操作；移动端会清理本次下载的临时目录。
      await destination.discard();
      rethrow;
    }
  }
}
