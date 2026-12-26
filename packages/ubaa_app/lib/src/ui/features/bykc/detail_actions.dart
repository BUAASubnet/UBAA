import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/loading.dart' show LoadingGlyph;
import '../../write_callbacks.dart' show BykcSignStarter;
import 'agenda_conflicts.dart' show BykcCourseWrite;
import 'display.dart' show uiBykcDisplayStatus;

String bykcWriteLabel(
  WriteOperation operation,
  int courseId, {
  int? pendingCourseId,
}) {
  final label = operation == WriteOperation.bykcSelectCourse ? '选课' : '退选';
  return pendingCourseId == courseId ? '$label中…' : label;
}

Widget bykcWriteIcon(
  WriteOperation operation,
  int courseId, {
  int? pendingCourseId,
}) => pendingCourseId == courseId
    ? const LoadingGlyph(dimension: 18)
    : Icon(
        operation == WriteOperation.bykcSelectCourse
            ? Icons.add_circle_outline
            : Icons.remove_circle_outline,
      );

Widget? bykcCourseListAction(
  BykcCourse course, {
  required bool writesEnabled,
  int? pendingCourseId,
  BykcCourseWrite? onWrite,
}) {
  if (onWrite == null) return null;
  final selected = course.selected == true;
  final full = uiBykcDisplayStatus(course) == BykcCourseStatus.full;
  final operation = selected
      ? WriteOperation.bykcDeselectCourse
      : WriteOperation.bykcSelectCourse;
  final action = selected
      ? course.deselectAction(writesEnabled: writesEnabled)
      : course.selectAction(writesEnabled: writesEnabled);
  // 缓存只有展示信息，预留相同的禁用按钮；回调必须由在线动作授权。
  final allowed =
      writesEnabled &&
      course.id > 0 &&
      action.eligibility == ActionEligibility.allowed &&
      (selected || !full);
  // 已满时直接说明原因，不只留一个灰掉的“选课”。
  if (!selected && full && pendingCourseId != course.id) {
    return OutlinedButton.icon(
      onPressed: null,
      icon: const Icon(Icons.block),
      label: const Text('已满'),
    );
  }
  final onPressed = allowed ? () => onWrite(operation, course.id) : null;
  // 可选的课用浅色实底按钮，与“已满”、不可选的灰色描边按钮一眼可分；退选保持描边。
  return selected
      ? OutlinedButton.icon(
          onPressed: onPressed,
          icon: bykcWriteIcon(
            operation,
            course.id,
            pendingCourseId: pendingCourseId,
          ),
          label: Text(
            bykcWriteLabel(
              operation,
              course.id,
              pendingCourseId: pendingCourseId,
            ),
          ),
        )
      : FilledButton.tonalIcon(
          onPressed: onPressed,
          icon: bykcWriteIcon(
            operation,
            course.id,
            pendingCourseId: pendingCourseId,
          ),
          label: Text(
            bykcWriteLabel(
              operation,
              course.id,
              pendingCourseId: pendingCourseId,
            ),
          ),
        );
}

/// 已选卡片：处在签到或签退时间内时直接给出对应按钮，否则保留退选。
Widget? bykcChosenCardAction(
  BykcChosenCourse course, {
  required bool writesEnabled,
  int? pendingCourseId,
  BykcCourseWrite? onWrite,
  BykcSignStarter? onSign,
}) {
  // 开放资格决定显示哪个按钮，签到点是否完整只影响能否点击。
  final signs = course
      .signActions(writesEnabled: writesEnabled)
      .where(
        (action) =>
            course.courseId > 0 &&
            action.courseId == course.courseId &&
            action.eligibility == ActionEligibility.allowed,
      )
      .toList(growable: false);
  if (signs.isEmpty) {
    if (onWrite == null) return null;
    final deselect = course.deselectAction(writesEnabled: writesEnabled);
    final allowed =
        writesEnabled &&
        course.courseId > 0 &&
        deselect.eligibility == ActionEligibility.allowed;
    return OutlinedButton.icon(
      onPressed: allowed
          ? () => onWrite(WriteOperation.bykcDeselectCourse, deselect.courseId)
          : null,
      icon: bykcWriteIcon(
        WriteOperation.bykcDeselectCourse,
        course.courseId,
        pendingCourseId: pendingCourseId,
      ),
      label: Text(
        bykcWriteLabel(
          WriteOperation.bykcDeselectCourse,
          course.courseId,
          pendingCourseId: pendingCourseId,
        ),
      ),
    );
  }
  return Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final action in signs)
        bykcSignButton(
          action,
          writesEnabled: writesEnabled,
          onSign: onSign,
          compact: true,
        ),
    ],
  );
}

Widget bykcSignButton(
  BykcSignAction action, {
  required bool writesEnabled,
  BykcSignStarter? onSign,
  bool compact = false,
}) {
  final enabled = writesEnabled && action.canSubmit && onSign != null;
  final onPressed = enabled ? () => onSign(action) : null;
  final entering = action.kind == BykcSignKind.signIn;
  final icon = Icon(entering ? Icons.login : Icons.logout);
  final label = entering ? '上课' : '下课';
  if (!compact) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: icon,
      label: Text('博雅$label'),
    );
  }
  final button = FilledButton.tonalIcon(
    onPressed: onPressed,
    icon: icon,
    label: Text(label),
  );
  // 禁用按钮不参与手势竞争，需在按钮范围内拦住外层卡片的详情导航。
  if (!enabled) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: () {},
      child: button,
    );
  }
  return button;
}
