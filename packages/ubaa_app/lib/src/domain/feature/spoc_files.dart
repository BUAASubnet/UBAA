import 'package:ubaa_bindings/ubaa_bindings.dart'
    show SpocCourse, SpocDownloadReceipt, SpocSubmittedFile;

import '../bhpan/models.dart';
import '../common/route.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show SpocCourse, SpocDownloadReceipt, SpocSubmittedFile;

extension SpocUploadProgress on BhpanTransferProgress {
  ({int number, int totalChunks})? get spocChunk {
    if (phase != BhpanTransferPhase.uploading || total <= 0) return null;
    const size = 2048000;
    final count = (total ~/ size).clamp(1, total);
    return (number: (bytes ~/ size + 1).clamp(1, count), totalChunks: count);
  }
}

final class SpocAttachment extends SpocSubmittedFile {
  const SpocAttachment({
    required super.fileId,
    super.fileName,
    this.sizeText,
    this.extension,
  });
  final String? sizeText, extension;
}

final class SpocCourseFile {
  const SpocCourseFile({
    required this.id,
    required this.name,
    required this.isFolder,
    required this.downloadAllowed,
    this.sizeText,
    this.extension,
    this.uploadedAtText,
  });
  final String id, name;
  final bool isFolder, downloadAllowed;
  final String? sizeText, extension, uploadedAtText;
}

typedef SpocRead<T> = ({T data, ConnectionMode route});

abstract interface class SpocFilesService {
  Future<SpocRead<List<SpocCourse>>> courses();
  Future<SpocRead<List<SpocCourseFile>>> courseFiles(
    String courseId, {
    String? folderId,
  });
  Future<SpocRead<SpocDownloadReceipt>> downloadAssignmentFile(
    SpocSubmittedFile file,
    String destPath,
  );
  Future<SpocRead<SpocDownloadReceipt>> downloadCourseFile(
    SpocCourseFile file,
    String destPath,
  );
}
