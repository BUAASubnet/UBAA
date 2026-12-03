import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'display.dart' show BykcInfoLine, uiBykcDate;
import 'section.dart' show BykcSection;

List<Widget> uiBykcContactFields(BykcCourseSupplement? supplement) => [
  BykcInfoLine('联系人', supplement?.courseContact),
  BykcInfoLine('联系电话', supplement?.courseContactMobile),
  BykcInfoLine('开课单位', supplement?.organizerCollegeName),
];

List<Widget> uiBykcSupplementSections(BykcCoursePresentation course) {
  final supplement = course.supplement;
  if (supplement == null) return const [];
  String? audience(List<String> values) =>
      values.isEmpty ? null : values.join('、');
  return [
    if (supplement.descriptionPlainText case final description?) ...[
      const SizedBox(height: 12),
      BykcSection('课程简介', [Text(_tidyParagraphs(description))]),
    ],
    if (course.audienceCampuses.isNotEmpty ||
        supplement.audienceColleges.isNotEmpty ||
        supplement.audienceTerms.isNotEmpty ||
        supplement.audienceGroups.isNotEmpty) ...[
      const SizedBox(height: 12),
      BykcSection('适用范围', [
        BykcInfoLine('校区', audience(course.audienceCampuses)),
        BykcInfoLine('学院', audience(supplement.audienceColleges)),
        BykcInfoLine('年级', audience(supplement.audienceTerms)),
        BykcInfoLine('人群', audience(supplement.audienceGroups)),
      ]),
    ],
  ];
}

final _blankLinesPattern = RegExp(r'\n{3,}');

/// 简介原文常带全角/半角缩进和连续空行；逐行去掉首尾空白，段落之间只留一空行。
String _tidyParagraphs(String text) => text
    .split('\n')
    .map((line) => line.trim())
    .join('\n')
    .replaceAll(_blankLinesPattern, '\n\n')
    .trim();

List<Widget> uiBykcDisplaySignFields(BykcSignDisplayConfig? config) => [
  BykcInfoLine(
    '上课开放',
    config?.signStartDate == null ? null : uiBykcDate(config!.signStartDate!),
  ),
  BykcInfoLine(
    '上课截止',
    config?.signEndDate == null ? null : uiBykcDate(config!.signEndDate!),
  ),
  BykcInfoLine(
    '下课开放',
    config?.signOutStartDate == null
        ? null
        : uiBykcDate(config!.signOutStartDate!),
  ),
  BykcInfoLine(
    '下课截止',
    config?.signOutEndDate == null ? null : uiBykcDate(config!.signOutEndDate!),
  ),
  BykcInfoLine(
    '上课点',
    config == null || config.signPointCount == 0
        ? null
        : '${config.signPointCount} 处',
  ),
];
