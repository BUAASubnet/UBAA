import 'feature/catalog.dart';

/// 本机选择只决定一轮只读查询，不作为模型提示词或工具参数。
enum AiReadTopic {
  grades('成绩与学分', feature: FeatureId.grades, hint: '课程名'),
  boya('博雅可选推荐', feature: FeatureId.bykc, hint: '课程、教师、类别或校区', paged: true),
  boyaChosen('已选博雅', feature: FeatureId.bykc, hint: '课程或类别'),
  boyaProgress('博雅达标情况', feature: FeatureId.bykc),
  course('课程主页', hint: '课程或教师'),
  spoc('SPOC 作业详情', feature: FeatureId.spoc, hint: '课程与作业标题'),
  judge('希冀作业与题分', feature: FeatureId.judge, hint: '课程与作业标题'),
  judgeAll('希冀作业与题分（含已截止）', feature: FeatureId.judge, hint: '课程与作业标题'),
  profile('个人资料摘要'),
  card('校园卡余额'),
  mail('未读邮件数'),
  network('网络流量与余额'),
  finance('财务收入', hint: '项目或年月'),
  health('体测报告'),
  loans('图书借阅', hint: '书名'),
  seats('座位预约记录', feature: FeatureId.libbook, paged: true),
  rooms('北京研讨室记录', feature: FeatureId.cgyy, paged: true),
  hangzhou('杭州空间预约记录', feature: FeatureId.hangzhouCgyy, paged: true),
  ihome('iHome 我的诉求', paged: true, hint: '类别、状态或内容'),
  ihomePublic('iHome 诉求广场', paged: true, hint: '类别、状态或内容'),
  notices('iHome 公告'),
  exercise('阳光打卡记录', feature: FeatureId.ygdk, paged: true);

  const AiReadTopic(this.label, {this.feature, this.hint, this.paged = false});
  final String label;
  final FeatureId? feature;
  final String? hint;
  final bool paged;
}

final class AiRecordSelection {
  const AiRecordSelection(
    this.topic, {
    this.filter = '',
    this.term = '',
    this.page = 1,
  });
  final AiReadTopic topic;
  final String filter, term;
  final int page;
}
