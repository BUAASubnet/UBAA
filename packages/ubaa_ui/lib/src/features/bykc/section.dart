import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'display.dart' show BykcInfoLine;

class BykcSection extends StatelessWidget {
  const BykcSection(this.title, this.children);
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    ),
  );
}

List<Widget> bykcCourseCountLines(BykcCoursePresentation course) => [
  BykcInfoLine('已报名', course.courseCurrentCount?.toString()),
  BykcInfoLine('人数上限', course.courseMaxCount?.toString()),
];
