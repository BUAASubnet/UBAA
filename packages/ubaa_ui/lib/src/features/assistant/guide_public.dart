import 'package:ubaa_domain/ubaa_domain.dart';

/// 校方报道只描述发布时的情况，不能代替本学期通知、个人资格或实时业务数据。
typedef _Source = ({String topic, String date, String scope, String url});
const _shahe = (
  topic: '沙河校区图书馆开馆一周年',
  date: '2026-10-23',
  scope: '沙河校区图书馆',
  url: 'https://news.buaa.edu.cn/info/1004/70089.htm',
);
const _study = (
  topic: '本科学籍管理改革（素材来自教务部）',
  date: '2026-03-26',
  scope: '本科生 · 2024 年 7 月修订的学籍办法概述，具体要求请核对本年级培养方案及现行办法',
  url: 'https://news.buaa.edu.cn/info/1002/68448.htm',
);

const _xueyuan = (
  topic: '2025 年度候选新闻中的馆舍改造介绍',
  date: '2025-12-26',
  scope: '学院路校区图书馆',
  url: 'https://news.buaa.edu.cn/info/1002/67842.htm',
);
const _hall = (
  topic: '两校区综合服务大厅秋季安排',
  date: '2026-09-01',
  scope: '学院路、沙河校区师生',
  url: 'https://news.buaa.edu.cn/info/1010/69676.htm',
);
const _repair = (
  topic: '总务部后勤报修与意见反馈渠道',
  date: '2025-07-08',
  scope: '北京两校区后勤服务',
  url: 'https://news.buaa.edu.cn/info/1002/66419.htm',
);

// 主题词只供离线索引使用。每条摘要都独立绑定出处，不包含操作参数。
const _facts = <(_Source, String, String, String)>[
  (
    _xueyuan,
    '阅览与自习空间',
    '自习 阅览 学习空间 桌椅 馆藏 图书馆设施 图书馆服务',
    '学院路馆调整了馆藏布局，增加了阅览桌椅和休闲家具。该报道未说明插座配置或当前开放时段。',
  ),
  (
    _shahe,
    '阅览区供电',
    '充电 插电 插座 电源 USB 自习 图书馆设施',
    '阅览区每个座位都配有电源插座，报道也提到了五孔插座和 USB 接口。',
  ),
  (_shahe, '独立学习空间', '安静 隔板 自习 一楼 暖光 学习空间', '一层西边的阅学区设有带隔板的座位，采用暖色照明。'),
  (
    _shahe,
    '小组讨论与通话',
    '研讨 讨论室 研讨间 研讨舱 电话舱 学习空间',
    '地上楼层设有 30 间研讨间、37 个研讨舱和 8 个电话舱。',
  ),
  (
    _shahe,
    '馆藏位置',
    '学者文库 航空文献 特色馆藏 二楼 六楼',
    '二层西边陈列北航学者著作，北边可查特色航空文献；六层南、北阅览室有航空航天学科资料。',
  ),
  (_shahe, '阅览与借还', '自助借还 借书 还书 座位管理 查座 图书馆服务', '馆内设自助借还设备和检索终端，手机端能查看座位状态。'),
  (
    _hall,
    '学院路综合服务大厅',
    '服务大厅 办事大厅 取号 人工窗口 自助服务区',
    '人工窗口 08:00–12:00、14:00–18:00，取号分别截止到 11:45、17:45。自助区全天开放，咨询电话 82315958。',
  ),
  (
    _hall,
    '沙河综合服务大厅',
    '服务大厅 办事大厅 取号 人工窗口 自助服务区',
    '人工窗口 08:30–11:30、14:00–17:30，取号分别截止到 11:15、17:15。自助区全天开放，咨询电话 61716599。',
  ),
  (_repair, '线上报修', '报修 维修 漏水 随手拍 水龙头', '用“随手拍”小程序拍照提交，可在线跟踪接单、维修和评价进度。'),
  (
    _repair,
    '后勤问询和意见反馈',
    '随手拍+ 诉求 意见反馈 后勤 问询 iHome',
    '两校区部分教室、场馆等处的“随手拍+”专用二维码可用于问询或反馈。总务部也收集 iHome 平台的意见。',
  ),
  (
    _study,
    '学业审核依据',
    '学籍 学籍管理 学业审核 培养方案 有效学分',
    '审核看主修专业培养方案内的有效学分是否达标。报道没有给出个人应修分数。',
  ),
  (
    _study,
    '学业预警与帮扶',
    '学业困难 辅导员 课程辅导 学业预警',
    '学校设有学业预警。遇到学习困难可联系辅导员沟通，课程问题可向任课教师寻求辅导和答疑。',
  ),
];

const publicCampusTitle = '北航公开资料 · 本机检索';

String _label(int number, _Source source) =>
    '[$number] ${source == _shahe || source == _xueyuan ? source.scope : source.topic}';

String _reference(int number, _Source source) {
  final validity = source == _hall
      ? '仅 2026 年秋季学期，其他学期和临时安排请查新通知'
      : '仅反映报道时情况，未公布截止日期';
  return '${_label(number, source)}\n北京航空航天大学 · 北航新闻网 · ${source.date}\n'
      '适用范围：${source.scope}\n有效期：$validity\n${source.url}\n';
}

// 中文短词按主题索引，较长表达允许与标题、摘要有多处相邻字重合。
Set<String> _pairs(String text) => {
  for (var i = 1; i < text.length; i++) text.substring(i - 1, i + 1),
};

bool _applicable(_Source source, String title, String query) {
  if (source == _study) {
    return !query.contains('研究生') || query.contains('本科');
  }
  final campuses = ['沙河', '学院路'].where(query.contains);
  if (campuses.isEmpty && (query.contains('杭州') || query.contains('雄安'))) {
    return false;
  }
  if (source == _hall) {
    final years = RegExp(r'20\d{2}').allMatches(query);
    if (years.any((m) => m[0] != '2026') ||
        ['春季', '春学期', '暑期', '寒假', '暑假', '下学期'].any(query.contains)) {
      return false;
    }
  }
  return campuses.isEmpty ||
      campuses.any(
        (c) => (source == _hall ? title : source.scope).contains(c),
      ) ||
      source == _repair;
}

/// 检索只读语料。没有命中时不拿应用帮助或另一个校区的内容补齐。
AiToolCard publicCampusSearch(String prompt) {
  final query = prompt.toLowerCase().replaceAll(RegExp(r'\s+'), '');
  // 校区只决定资料范围，不作为主题命中。
  final pairs = _pairs(query.replaceAll(RegExp('学院路|沙河|校区'), ' '));
  final results = <({int score, _Source source, String title, String text})>[];
  for (final (source, title, terms, text) in _facts) {
    if (!_applicable(source, title, query)) continue;
    final exact = terms.toLowerCase().split(' ').where(query.contains);
    final overlap = _pairs(
      '$title $text'.toLowerCase(),
    ).intersection(pairs).length;
    if (exact.isEmpty && overlap < 2) continue;
    results.add((
      score: exact.length + overlap,
      source: source,
      title: title,
      text: text,
    ));
  }
  results.sort((a, b) => b.score.compareTo(a.score));
  final references = <_Source, int>{};
  final rows = <AiCardRow>[];
  for (final hit in results) {
    final number = references.putIfAbsent(
      hit.source,
      () => references.length + 1,
    );
    rows.add((
      source: _label(number, hit.source),
      title: hit.title,
      timing: hit.text,
      location: null,
    ));
  }
  return AiToolCard(
    title: publicCampusTitle,
    range: '校方报道与通知摘要，按所标校区、对象和时间适用',
    rows: rows,
    coverage: [for (final e in references.entries) _reference(e.value, e.key)],
    unknown: rows.isEmpty,
    note: rows.isEmpty
        ? '没有找到适用的公开依据，无法核实。请核对学校正式通知。'
        : '只列出资料能支持的内容。实时状态、临时调整、个人资格和未列事项无法核实，请以校方最新通知为准。',
  );
}
