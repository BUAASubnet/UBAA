import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show
        BridgeClient,
        BridgeError,
        BridgeReadMeta,
        BridgeSpocDownloadKind,
        SpocDownloadReceipt;
import 'package:ubaa_app/domain.dart';

import '../../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../../bridge_exceptions.dart';
import '../../support/mapping.dart' show bridgeMapError;

final class BridgeSpocFilesService implements SpocFilesService {
  const BridgeSpocFilesService(this.client);
  final rust.BridgeClient client;

  Future<T> _read<T>(Future<T> Function() call) async {
    try {
      return await call();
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
  Future<SpocRead<List<SpocCourse>>> courses() => _read(() async {
    final (data, meta) = await client.spocCourses();
    return (route: meta.route, data: data);
  });

  @override
  Future<SpocRead<List<SpocCourseFile>>> courseFiles(
    String courseId, {
    String? folderId,
  }) => _read(() async {
    final (data, meta) = await client.spocCourseFiles(
      courseId: courseId,
      folderId: folderId,
    );
    return (
      route: meta.route,
      data: [
        for (final item in data)
          SpocCourseFile(
            id: item.id,
            name: item.name,
            isFolder: item.isFolder,
            downloadAllowed: item.downloadAllowed,
            sizeText: item.sizeText,
            extension: item.extension_,
            uploadedAtText: item.uploadedAtText,
          ),
      ],
    );
  });

  SpocRead<SpocDownloadReceipt> _receipt(
    (rust.SpocDownloadReceipt, rust.BridgeReadMeta) result,
  ) => (route: result.$2.route, data: result.$1);

  @override
  Future<SpocRead<SpocDownloadReceipt>> downloadAssignmentFile(
    SpocSubmittedFile file,
    String destPath,
  ) => _read(
    () async => _receipt(
      await client.spocDownload(
        kind: rust.BridgeSpocDownloadKind.assignmentFile,
        id: file.fileId,
        name: file.fileName,
        destPath: destPath,
      ),
    ),
  );

  @override
  Future<SpocRead<SpocDownloadReceipt>> downloadCourseFile(
    SpocCourseFile file,
    String destPath,
  ) => _read(() async {
    if (file.isFolder || !file.downloadAllowed) {
      throw const BackendException(UbaaErrorCode.invalidInput);
    }
    return _receipt(
      await client.spocDownload(
        kind: rust.BridgeSpocDownloadKind.courseFile,
        id: file.id,
        name: file.name,
        destPath: destPath,
      ),
    );
  });
}
