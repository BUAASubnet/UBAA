import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show BridgeClient, BridgeError, BridgeReadMeta, BridgeSpocDownloadKind;
import 'package:ubaa_app/domain.dart';

import '../../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../../bridge_exceptions.dart';
import '../../support/mapping.dart' show bridgeMapError;

final class BridgeSpocFilesService implements SpocFilesService {
  const BridgeSpocFilesService(this.client);
  final rust.BridgeClient client;

  Future<ReadResult<T>> _read<T>(
    Future<(T, rust.BridgeReadMeta)> Function() call,
  ) async {
    try {
      final (data, meta) = await call();
      return ReadResult(data: data, resolvedRoute: meta.route);
    } on rust.BridgeError catch (error, stack) {
      Error.throwWithStackTrace(
        UbaaErrorMapper.fromObject(bridgeMapError(error)),
        stack,
      );
    } on PanicException catch (_, stack) {
      Error.throwWithStackTrace(
        UbaaErrorMapper.fromCode(UbaaErrorCode.internalError),
        stack,
      );
    }
  }

  @override
  Future<ReadResult<List<SpocCourse>>> courses() => _read(client.spocCourses);
  @override
  Future<ReadResult<List<SpocCourseFile>>> courseFiles(
    String courseId, {
    String? folderId,
  }) => _read(
    () => client.spocCourseFiles(courseId: courseId, folderId: folderId),
  );

  @override
  Future<ReadResult<SpocDownloadReceipt>> downloadAssignmentFile(
    SpocSubmittedFile file,
    String destPath,
  ) => _read(
    () => client.spocDownload(
      kind: rust.BridgeSpocDownloadKind.assignmentFile,
      id: file.fileId,
      name: file.fileName,
      destPath: destPath,
    ),
  );

  @override
  Future<ReadResult<SpocDownloadReceipt>> downloadCourseFile(
    SpocCourseFile file,
    String destPath,
  ) => _read(() async {
    if (file.isFolder || !file.downloadAllowed) {
      throw const BackendException(UbaaErrorCode.invalidInput);
    }
    return client.spocDownload(
      kind: rust.BridgeSpocDownloadKind.courseFile,
      id: file.id,
      name: file.name,
      destPath: destPath,
    );
  });
}
