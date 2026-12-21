import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';

import '../../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../../support/mapping.dart' show bridgeMapError;

final class BridgeClassroomService implements ClassroomService {
  const BridgeClassroomService(this.client);
  final BridgeClient client;

  Future<ClassroomRead<T>> _read<T>(
    Future<(T, BridgeReadMeta)> Function() call,
  ) async {
    try {
      final (data, meta) = await call();
      return (data: data, route: meta.route);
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
  Future<ClassroomRead<ClassroomCatalog>> catalog(String kcid) =>
      _read(() async {
        final (catalog, meta) = await client.spocClassroomCatalog(kcid: kcid);
        return (
          ClassroomCatalog(
            courseId: catalog.courseId,
            title: catalog.title,
            teachers: catalog.teachers,
            termName: catalog.termName,
            sessions: [
              for (final period in catalog.sessions)
                ClassroomSessionSummary(
                  subId: period.subId,
                  title: period.title,
                  week: period.week,
                  startSecs: period.startSecs,
                  endSecs: period.endSecs,
                  room: period.room,
                  lecturer: period.lecturer,
                  status: _status(period.status),
                ),
            ],
          ),
          meta,
        );
      });

  @override
  Future<ClassroomRead<ClassroomSession>> session(
    String courseId,
    String subId,
  ) => _read(() async {
    final (session, meta) = await client.spocClassroomSession(
      courseId: courseId,
      subId: subId,
    );
    return (
      ClassroomSession(
        title: session.title,
        startSecs: session.startSecs,
        endSecs: session.endSecs,
        status: _status(session.status),
        sources: [
          for (final source in session.sources)
            ClassroomPlaybackSource(
              kind: switch (source.kind) {
                PlaybackKind.teacher => ClassroomPlaybackKind.teacher,
                PlaybackKind.slides => ClassroomPlaybackKind.slides,
                PlaybackKind.student => ClassroomPlaybackKind.student,
              },
              url: source.url,
              durationSecs: source.durationSecs,
              timeOffsetSecs: source.timeOffsetSecs,
              resourceGuid: source.resourceGuid,
            ),
        ],
      ),
      meta,
    );
  });

  @override
  Future<ClassroomRead<ClassroomTranscript>> transcript(
    String subId,
    String resourceGuid,
  ) => _read(() async {
    final (result, meta) = await client.spocClassroomTranscript(
      subId: subId,
      resourceGuid: resourceGuid,
    );
    return (
      ClassroomTranscript(
        segments: [
          for (final segment in result.segments)
            ClassroomTranscriptSegment(
              beginMs: segment.beginMs,
              endMs: segment.endMs,
              text: segment.text,
            ),
        ],
      ),
      meta,
    );
  });

  @override
  Future<ClassroomRead<ClassroomSummary>> summary(
    String subId,
    String resourceGuid,
  ) => _read(() async {
    final (summary, meta) = await client.spocClassroomSummary(
      subId: subId,
      resourceGuid: resourceGuid,
    );
    return (
      ClassroomSummary(
        summary: summary.summary,
        keywords: summary.keywords,
        qa: [
          for (final item in summary.qa)
            ClassroomQuestion(
              question: item.question,
              answer: item.answer,
              startMs: item.startMs,
            ),
        ],
        chapters: [
          for (final item in summary.chapters)
            ClassroomChapter(
              startMs: item.startMs,
              endMs: item.endMs,
              headline: item.headline,
              summary: item.summary,
            ),
        ],
      ),
      meta,
    );
  });

  @override
  Future<ClassroomRead<ClassroomSlides>> slides(
    String courseId,
    String subId,
    String resourceGuid,
  ) => _read(() async {
    final (result, meta) = await client.spocClassroomSlides(
      courseId: courseId,
      subId: subId,
      resourceGuid: resourceGuid,
    );
    return (
      ClassroomSlides(
        slides: [
          for (final slide in result.slides)
            ClassroomSlide(
              offsetMs: slide.offsetMs,
              imageUrl: slide.imageUrl,
              thumbUrl: slide.thumbUrl,
            ),
        ],
      ),
      meta,
    );
  });
}

ClassroomStatus _status(BridgeClassroomStatus status) => switch (status) {
  BridgeClassroomStatus.live => ClassroomStatus.live,
  BridgeClassroomStatus.replay => ClassroomStatus.replay,
  BridgeClassroomStatus.noReplay => ClassroomStatus.noReplay,
  BridgeClassroomStatus.upcoming => ClassroomStatus.upcoming,
  BridgeClassroomStatus.tencentMeeting => ClassroomStatus.tencentMeeting,
  BridgeClassroomStatus.other => ClassroomStatus.other,
};
