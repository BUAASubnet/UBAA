import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        SpocAttachment,
        SpocCourseFile,
        SpocCourse,
        SpocDownloadReceipt,
        SpocSubmittedFile;

import '../bhpan/models.dart';
import '../store/read_result.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        SpocAttachment,
        SpocCourseFile,
        SpocCourse,
        SpocDownloadReceipt,
        SpocSubmittedFile;

extension SpocUploadProgress on BhpanTransferProgress {
  ({int number, int totalChunks})? get spocChunk {
    if (phase != BhpanTransferPhase.uploading || total <= 0) return null;
    const size = 2048000;
    final count = (total ~/ size).clamp(1, total);
    return (number: (bytes ~/ size + 1).clamp(1, count), totalChunks: count);
  }
}

extension SpocCourseFileX on SpocCourseFile {
  String? get fileExtension => extension_;
}

extension SpocAttachmentX on SpocAttachment {
  String? get fileExtension => extension_;
}

typedef SpocZipTransfer = void Function(BhpanTransferTask? transfer);

abstract interface class SpocFilesService {
  Future<ReadResult<List<SpocCourse>>> courses();
  Future<ReadResult<List<SpocCourseFile>>> courseFiles(
    String courseId, {
    String? folderId,
  });
  Future<ReadResult<SpocDownloadReceipt>> downloadAssignmentFile(
    SpocSubmittedFile file,
    String destPath,
  );
  Future<ReadResult<SpocDownloadReceipt>> downloadCourseFile(
    SpocCourseFile file,
    String destPath,
  );
  Future<ReadResult<SpocDownloadReceipt>> downloadCourseZip(
    List<String> ids,
    String destPath,
    SpocZipTransfer onTransfer,
  );
}
