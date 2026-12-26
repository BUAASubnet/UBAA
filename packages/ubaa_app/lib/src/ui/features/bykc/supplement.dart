import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import 'display.dart' show BykcInfoLine, uiBykcDate;
import 'section.dart' show BykcSection;

List<Widget> uiBykcContactFields(BykcCourseFullDetail? detail) => [
  BykcInfoLine('联系人', detail?.courseContact),
  BykcInfoLine('联系电话', detail?.courseContactMobile),
  BykcInfoLine('开课单位', detail?.organizerCollegeName),
];

List<Widget> uiBykcSupplementSections(BykcCourseFullDetail detail) {
  String? audience(List<String> values) =>
      values.isEmpty ? null : values.join('、');
  final campuses = detail.course.audienceCampuses;
  return [
    if (detail.descriptionPlainText case final description?) ...[
      const SizedBox(height: 12),
      BykcSection('课程简介', [Text(_tidyParagraphs(description))]),
    ],
    if (campuses.isNotEmpty ||
        detail.audienceColleges.isNotEmpty ||
        detail.audienceTerms.isNotEmpty ||
        detail.audienceGroups.isNotEmpty) ...[
      const SizedBox(height: 12),
      BykcSection('适用范围', [
        BykcInfoLine('校区', audience(campuses)),
        BykcInfoLine('学院', audience(detail.audienceColleges)),
        BykcInfoLine('年级', audience(detail.audienceTerms)),
        BykcInfoLine('人群', audience(detail.audienceGroups)),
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

List<Widget> uiBykcDisplaySignFields(BykcSignConfig? config) => [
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
    config == null || config.signPoints.isEmpty
        ? null
        : '${config.signPoints.length} 处',
  ),
];
