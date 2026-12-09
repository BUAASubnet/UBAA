import 'package:meta/meta.dart';

import '../common/account_scope.dart';

/// 首页和普通功能页中展示的只读功能。
enum FeatureId {
  schedule,
  exam,
  grades,
  bykc,
  classroom,
  spoc,
  judge,
  libbook,
  signin,
  cgyy,
  ygdk,
  evaluation,
  hangzhouCgyy,
}

/// 普通功能页的稳定顺序。
const ordinaryFeatureIds = <FeatureId>[
  FeatureId.schedule,
  FeatureId.exam,
  FeatureId.grades,
  FeatureId.bykc,
  FeatureId.classroom,
  FeatureId.spoc,
  FeatureId.judge,
  FeatureId.libbook,
];

/// 高级功能页的稳定顺序。
const advancedFeatureIds = <FeatureId>[
  FeatureId.signin,
  FeatureId.cgyy,
  FeatureId.hangzhouCgyy,
  FeatureId.ygdk,
  FeatureId.evaluation,
];

/// 学习任务导航；旧目录仍保留兼容公开合同。
const learningFeatureIds = <FeatureId>[
  FeatureId.schedule,
  FeatureId.exam,
  FeatureId.grades,
  FeatureId.classroom,
  FeatureId.spoc,
  FeatureId.judge,
  FeatureId.evaluation,
];

/// 校园生活任务导航。
const campusFeatureIds = <FeatureId>[
  FeatureId.bykc,
  FeatureId.libbook,
  FeatureId.signin,
  FeatureId.cgyy,
  FeatureId.hangzhouCgyy,
  FeatureId.ygdk,
];

@immutable
class FeatureAudience {
  const FeatureAudience({required this.campuses, this.academicKinds});

  static const all = FeatureAudience(
    campuses: {CampusArea.beijing, CampusArea.hangzhou},
  );
  static const undergraduate = FeatureAudience(
    campuses: {CampusArea.beijing, CampusArea.hangzhou},
    academicKinds: {StudentKind.undergraduate},
  );

  final Set<CampusArea> campuses;
  final Set<StudentKind>? academicKinds;

  bool matches(AccountScope scope) {
    final academic = scope.academic;
    final kinds = academicKinds;
    return campuses.contains(scope.effectiveCampus) &&
        (kinds == null || academic == null || kinds.contains(academic));
  }
}

FeatureAudience featureAudience(FeatureId feature) => switch (feature) {
  FeatureId.schedule => FeatureAudience.all,
  FeatureId.exam => FeatureAudience.all,
  FeatureId.grades => FeatureAudience.all,
  FeatureId.bykc => FeatureAudience.undergraduate,
  FeatureId.classroom => FeatureAudience.all,
  FeatureId.spoc => FeatureAudience.all,
  FeatureId.judge => FeatureAudience.all,
  FeatureId.libbook => FeatureAudience.all,
  FeatureId.signin => FeatureAudience.all,
  FeatureId.cgyy => const FeatureAudience(campuses: {CampusArea.beijing}),
  FeatureId.hangzhouCgyy => const FeatureAudience(
    campuses: {CampusArea.hangzhou},
  ),
  FeatureId.ygdk => FeatureAudience.undergraduate,
  FeatureId.evaluation => FeatureAudience.all,
};

extension FeatureIdText on FeatureId {
  String get title => switch (this) {
    FeatureId.schedule => '课表查询',
    FeatureId.exam => '考试查询',
    FeatureId.grades => '成绩查询',
    FeatureId.bykc => '博雅课程',
    FeatureId.classroom => '空教室查询',
    FeatureId.spoc => 'SPOC作业',
    FeatureId.judge => '希冀作业',
    FeatureId.libbook => '图书馆座位',
    FeatureId.signin => '每日课程',
    FeatureId.cgyy => '研讨室预约',
    FeatureId.ygdk => '阳光打卡',
    FeatureId.evaluation => '教学评教',
    FeatureId.hangzhouCgyy => '杭州空间预约',
  };

  String get description => switch (this) {
    FeatureId.schedule => '查看课程表，支持周视图和学期切换',
    FeatureId.exam => '查看考试安排，支持学期切换',
    FeatureId.grades => '查看课程成绩、学分和绩点',
    FeatureId.bykc => '浏览选课，查看已选课程',
    FeatureId.classroom => '查询各校区空闲教室',
    FeatureId.spoc => '查看当前学期作业与提交状态',
    FeatureId.judge => '聚合希冀平台作业与提交进度',
    FeatureId.libbook => '查看图书馆座位和预约记录',
    FeatureId.signin => '查看今日课程上课状态',
    FeatureId.cgyy => '查询、预约和管理研讨室',
    FeatureId.ygdk => '查看学期进度与打卡记录',
    FeatureId.evaluation => '查看待评课程和完成进度',
    FeatureId.hangzhouCgyy => '预约和管理杭州校区免费场馆（暂只支持直连）',
  };

  String get wireName => switch (this) {
    FeatureId.schedule => 'schedule',
    FeatureId.exam => 'exam',
    FeatureId.grades => 'grades',
    FeatureId.bykc => 'bykc',
    FeatureId.classroom => 'classroom',
    FeatureId.spoc => 'spoc',
    FeatureId.judge => 'judge',
    FeatureId.libbook => 'libbook',
    FeatureId.signin => 'signin',
    FeatureId.cgyy => 'cgyy',
    FeatureId.ygdk => 'ygdk',
    FeatureId.evaluation => 'evaluation',
    FeatureId.hangzhouCgyy => 'hangzhou_cgyy',
  };
}
