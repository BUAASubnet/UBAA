import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:ubaa_app/domain.dart';

class CourseHubEntries extends InheritedWidget {
  const CourseHubEntries({
    required this.snapshot,
    required this.open,
    required this.term,
    this.source,
    this.ensureLoaded,
    required super.child,
  });
  final CourseHubSnapshot snapshot;
  final ValueChanged<String> open;
  final String? term;
  final ValueListenable<CourseHubSnapshot>? source;
  final VoidCallback? ensureLoaded;
  static Widget wrap(
    ValueListenable<CourseHubSnapshot>? source,
    String? term,
    Widget child,
    ValueChanged<String> open, {
    VoidCallback? ensureLoaded,
  }) {
    if (source == null) return child;
    return _CourseHubEntriesScope(
      source: source,
      term: term,
      open: open,
      ensureLoaded: ensureLoaded,
      child: child,
    );
  }

  static CourseHubEntries? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CourseHubEntries>();

  VoidCallback? course(String? key) {
    if (key == null || key.isEmpty) return null;
    final matched = snapshot.courses.any((item) => item.key == key);
    return matched ? () => open(key) : null;
  }

  VoidCallback? schedule(String code, String? weekTerm) {
    if (snapshot.termCode == null || (weekTerm ?? term) != snapshot.termCode)
      return null;
    final course = snapshot.courses
        .where((item) => item.courseCode == code)
        .singleOrNull;
    return course == null ? null : () => open(course.key);
  }

  VoidCallback? spocCourse(String courseId) {
    final matched = snapshot.courses
        .where(
          (course) =>
              course.spocCourses.any((entry) => entry.courseId == courseId),
        )
        .singleOrNull;
    return matched == null ? null : () => open(matched.key);
  }

  VoidCallback? judgeCourse(String courseId) {
    final matched = snapshot.courses
        .where(
          (course) => course.judgeLinks.any(
            (entry) => entry.linked && entry.judgeCourseId == courseId,
          ),
        )
        .singleOrNull;
    return matched == null ? null : () => open(matched.key);
  }

  VoidCallback? spocGroup(List<SpocAssignmentSummary> items) {
    String? key;
    for (final item in items) {
      final matched = snapshot.courses
          .where(
            (course) => course.spocCourses.any(
              (entry) => entry.courseId == item.courseId,
            ),
          )
          .singleOrNull;
      if (matched == null || (key != null && key != matched.key)) return null;
      key = matched.key;
    }
    return key == null ? null : () => open(key!);
  }

  VoidCallback? judgeGroup(List<JudgeAssignmentSummary> items) {
    String? key;
    for (final item in items) {
      final matched = snapshot.courses
          .where(
            (course) => course.judgeLinks.any(
              (entry) => entry.linked && entry.judgeCourseId == item.courseId,
            ),
          )
          .singleOrNull;
      if (matched == null || (key != null && key != matched.key)) return null;
      key = matched.key;
    }
    return key == null ? null : () => open(key!);
  }

  @override
  bool updateShouldNotify(CourseHubEntries old) =>
      old.snapshot != snapshot ||
      old.term != term ||
      old.open != open ||
      old.source != source ||
      old.ensureLoaded != ensureLoaded;
}

class _CourseHubEntriesScope extends StatefulWidget {
  const _CourseHubEntriesScope({
    required this.source,
    required this.term,
    required this.open,
    required this.ensureLoaded,
    required this.child,
  });

  final ValueListenable<CourseHubSnapshot> source;
  final String? term;
  final ValueChanged<String> open;
  final VoidCallback? ensureLoaded;
  final Widget child;

  @override
  State<_CourseHubEntriesScope> createState() => _CourseHubEntriesScopeState();
}

class _CourseHubEntriesScopeState extends State<_CourseHubEntriesScope> {
  String? _builtTermCode;

  void _handleOpen(String key) {
    if (widget.source.value.termCode == _builtTermCode) {
      widget.open(key);
    }
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<CourseHubSnapshot>(
        valueListenable: widget.source,
        child: widget.child,
        builder: (_, snapshot, child) {
          _builtTermCode = snapshot.termCode;
          return CourseHubEntries(
            snapshot: snapshot,
            term: widget.term,
            source: widget.source,
            ensureLoaded: widget.ensureLoaded,
            open: _handleOpen,
            child: child!,
          );
        },
      );
}
