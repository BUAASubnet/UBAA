import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';

import '../../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../../support/mapping.dart' show bridgeMapError;

final class BridgeClassroomService implements ClassroomService {
  const BridgeClassroomService(this.client);
  final BridgeClient client;

  Future<ReadResult<T>> _read<T>(
    Future<(T, BridgeReadMeta)> Function() call,
  ) async {
    try {
      final (data, meta) = await call();
      return ReadResult(data: data, resolvedRoute: meta.route);
    } on BridgeError catch (error, stack) {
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
  Future<ReadResult<ClassroomCatalog>> catalog(String kcid) =>
      _read(() => client.spocClassroomCatalog(kcid: kcid));

  @override
  Future<ReadResult<ClassroomSession>> session(String courseId, String subId) =>
      _read(
        () => client.spocClassroomSession(courseId: courseId, subId: subId),
      );

  @override
  Future<ReadResult<ClassroomTranscript>> transcript(
    String subId,
    String resourceGuid,
  ) => _read(
    () => client.spocClassroomTranscript(
      subId: subId,
      resourceGuid: resourceGuid,
    ),
  );

  @override
  Future<ReadResult<ClassroomSummary>> summary(
    String subId,
    String resourceGuid,
  ) => _read(
    () => client.spocClassroomSummary(subId: subId, resourceGuid: resourceGuid),
  );

  @override
  Future<ReadResult<ClassroomSlides>> slides(
    String courseId,
    String subId,
    String resourceGuid,
  ) => _read(
    () => client.spocClassroomSlides(
      courseId: courseId,
      subId: subId,
      resourceGuid: resourceGuid,
    ),
  );
}
