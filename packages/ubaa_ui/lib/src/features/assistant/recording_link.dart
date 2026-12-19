import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/scope_boundary.dart';
import '../spoc_classroom/player_page.dart';
import 'assistant_shell.dart';

Future<void> openRecording(
  BuildContext context,
  AiRecordingPoint point,
  AssistantShell? shell,
  ValueNotifier<int> generation,
  bool Function() current,
) async {
  final access = shell?.details.assignmentAccess.classroom;
  try {
    if (access != null && current()) {
      final courses = await access.courses();
      if (current() &&
          courses.data.any((course) => course.courseId == point.kcid)) {
        final catalog = (await access.service.catalog(point.kcid)).data;
        final session = catalog.sessions
            .where(
              (item) =>
                  item.subId == point.subId &&
                  item.status == ClassroomStatus.replay,
            )
            .singleOrNull;
        if (catalog.courseId == point.courseId &&
            session != null &&
            current() &&
            context.mounted) {
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => UiScopeBoundary(
                generation: generation,
                child: ClassroomPlayerPage(
                  access: access,
                  courseId: catalog.courseId,
                  courseTitle: catalog.title,
                  session: session,
                  initialPosition: Duration(seconds: point.seconds),
                ),
              ),
            ),
          );
          return;
        }
      }
    }
  } on Object {
    if (!context.mounted) return;
  }
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('无法打开录播，请核对当前账号和课节是否仍可回放。')));
  }
}
