import 'package:ubaa_domain/ubaa_domain.dart';

// 只校验 Rig 已选的业务，不替模型改选，也不从历史、筛选片段或工具结果授予权限。
// 一轮仅查一项。无法确认用户直接要求查询的对象时，交回本机选择器。
bool allowsRecordRead(String prompt, AiReadTopic proposed) =>
    requestedRecord(prompt) == proposed;

AiReadTopic? requestedRecord(String prompt) {
  final text = prompt.trim().toLowerCase().replaceAll(RegExp(r'[ \t]+'), '');
  if (_indirect.hasMatch(text)) return null;
  final candidates = AiReadTopic.values.where(
    (topic) => text.endsWith(topic.label.toLowerCase()) || _named(topic, text),
  );
  final proposed = candidates.singleOrNull;
  if (proposed == null) return null;
  return text == proposed.label.toLowerCase() ||
          _request.hasMatch(text) ||
          _question.hasMatch(text)
      ? proposed
      : null;
}

final _indirect = RegExp(
  r'''[“”「」『』《》"'`：:\n;；]|不要|不用|别查|不查|无需|禁止|拒绝|取消|忽略|翻译|转述|解释|举例|怎么|如何|什么是|为什么|他人|别人|同学的''',
);
final _request = RegExp(
  r'^(?:麻烦|请|能否|可以|帮我|给我|替我|我想|我想要|能不能)*(?:查|看|列|显示|展示|推荐|统计|算一下|告诉我|找一下)',
);
final _question = RegExp(r'多少|几[门本条项封次]|哪些|什么书|有没有|还剩|到期了?吗|了吗|达标没');

bool _named(AiReadTopic topic, String text) {
  bool mentions(List<String> names) => names.any(text.contains);
  final boya = text.contains('博雅');
  final progress = mentions(const ['达标', '要求', '进度', '修够']);
  final chosen = mentions(const ['已选', '选了', '选过', '已修']);
  final judge = mentions(const ['希冀', 'judge']);
  final expired = mentions(const ['已截止', '过期', '含截止', '全部作业']);
  return switch (topic) {
    AiReadTopic.grades => mentions(const ['成绩', '学分', '绩点', 'gpa']),
    AiReadTopic.boya => boya && !progress && !chosen,
    AiReadTopic.boyaChosen => boya && chosen && !progress,
    AiReadTopic.boyaProgress => boya && progress,
    AiReadTopic.course => mentions(const ['课程主页', '课程汇总', '课程首页']),
    AiReadTopic.spoc => text.contains('spoc') && text.contains('作业'),
    AiReadTopic.judge => judge && !expired,
    AiReadTopic.judgeAll => judge && expired,
    AiReadTopic.profile => mentions(const ['个人资料', '个人信息', '我的院系', '我的姓名']),
    AiReadTopic.card => mentions(const ['校园卡', '一卡通', '饭卡']),
    AiReadTopic.mail => mentions(const ['邮件', '邮箱']),
    AiReadTopic.network => mentions(const ['流量', '网络余额', '校园网余额', '网费']),
    AiReadTopic.finance => mentions(const [
      '财务收入',
      '收入记录',
      '奖学金发放记录',
      '助学金发放记录',
      '奖学金到账',
      '助学金到账',
      '工资收入',
      '我的收入',
      '财务明细',
    ]),
    AiReadTopic.health => mentions(const ['体测', '体质测试']),
    AiReadTopic.loans => mentions(const [
      '借阅',
      '借书',
      '在借',
      '借了',
      '借过',
      '借的书',
      '书没还',
      '书要还',
    ]),
    AiReadTopic.seats => mentions(const ['座位预约', '预约座位', '选座记录', '预约的座位']),
    AiReadTopic.rooms => !text.contains('杭州') && text.contains('研讨室'),
    AiReadTopic.hangzhou =>
      text.contains('杭州') && mentions(const ['空间', '场馆', '研讨室']),
    AiReadTopic.ihome => text.contains('我的诉求'),
    AiReadTopic.ihomePublic => mentions(const ['诉求广场', '公开诉求']),
    AiReadTopic.notices => text.contains('ihome') && text.contains('公告'),
    AiReadTopic.exercise => mentions(const ['阳光打卡', '阳光跑', '打卡记录']),
  };
}
