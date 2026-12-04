import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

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

  VoidCallback? group(List<FeatureDetail> details) {
    String? key;
    for (final detail in details) {
      final item = detail.presentation;
      final course = snapshot.courses
          .where(
            (course) => switch (item) {
              SpocAssignmentPresentation p => course.spocCourses.any(
                (entry) => entry.courseId == p.courseId,
              ),
              JudgeAssignmentPresentation p => course.judgeLinks.any(
                (entry) => entry.linked && entry.judgeCourseId == p.courseId,
              ),
              // structure: open-set 课程主页分组仅匹配作业类表现对象
              _ => false,
            },
          )
          .singleOrNull;
      if (course == null || (key != null && key != course.key)) return null;
      key = course.key;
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
