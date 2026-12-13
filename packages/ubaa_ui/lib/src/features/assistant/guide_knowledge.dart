import 'package:ubaa_domain/ubaa_domain.dart';

import 'guide_public.dart';

/// 摘录自 docs/site/features、当前借阅与云打印页面，区分应用说明和学校规定。
typedef _Excerpt = ({String source, String scope, String quote});
const _guide = <AiGuideCommand, _Excerpt>{
  AiGuideCommand.seatHelp: (
    source: '图书馆座位 · 预约座位',
    scope: '各楼馆的分区与日期，实时状态以预约页为准',
    quote: '示意图的颜色不代表座位是否可用。开放时间由学校按分区和日期设定。',
  ),
  AiGuideCommand.roomHelp: (
    source: '研讨室预约 · 北京校区（学院路 / 沙河）',
    scope: '北京校区研讨室',
    quote: '在“预约”中选择日期，再按校区（全部、学院路、沙河）和楼层筛选。',
  ),
  AiGuideCommand.hangzhouHelp: (
    source: '研讨室预约 · 杭州国际校园',
    scope: '杭州国际校园场馆，固定直连',
    quote: '选定可预约时段后填写联系电话并完成拼图滑块验证，再提交预约。',
  ),
  AiGuideCommand.boyaHelp: (
    source: '博雅课程 · 注意事项',
    scope: '本科生博雅课程，以实时规则为准',
    quote: '能否选课、退选、上课由学校的实时规则决定。截止时间已过、名额变化或报名条件不明确时，按钮可能不可用。',
  ),
  AiGuideCommand.attendanceHelp: (
    source: '博雅课程 · 上课与下课',
    scope: '本科生已选课程',
    quote: '在“上课信息”中查看考勤和考核状态，点“查看上课与下课”了解开放时间与地点。',
  ),
  AiGuideCommand.gradesHelp: (
    source: '成绩查询 · 注意事项',
    scope: '跨学期统计',
    quote: '全部学期统计需要逐个读取学期，读取未完成时会显示“部分统计”，并注明已读取的学期数。',
  ),
  AiGuideCommand.financeHelp: (
    source: '财务查询 · 注意事项',
    scope: '学校录入的财务记录',
    quote: '记录来自学校财务系统的录入信息，到账以银行为准。实际到账时间和金额请核对银行记录，有疑问请向学校相应部门确认。',
  ),
  AiGuideCommand.evaluationHelp: (
    source: '教学评教 · 注意事项',
    scope: '当前可评课程',
    quote: '批量提交时，如果某门课程结果未确认，后续课程会停止提交。先到学校系统核对，已经成功的课程不要重复提交。',
  ),
  AiGuideCommand.classroomHelp: (
    source: '空教室查询 · 注意事项',
    scope: '课程占用数据',
    quote: '空闲信息只反映课程占用情况，不保证教室开放，也不能代替学校的场地使用规定。',
  ),
  AiGuideCommand.exerciseHelp: (
    source: '阳光打卡 · 查看进度与记录',
    scope: '首页周提醒',
    quote: '打开“首页提醒”后，首页会提醒你本周的阳光打卡。',
  ),
  AiGuideCommand.loanHelp: (
    source: '当前借阅 · 续借提示',
    scope: '本账号在借图书',
    quote: '续借结果与应还日期以学校图书馆记录为准。',
  ),
  AiGuideCommand.printHelp: (
    source: '图书馆云打印 · 打印说明',
    scope: '图书馆自助设备',
    quote: '多选本机文件并设置打印选项。上传成功后，在待打印中核对文档和页数，再到图书馆自助设备登录取件。',
  ),
  AiGuideCommand.scanHelp: (
    source: '图书馆云打印 · 扫描说明',
    scope: '图书馆自助设备',
    quote: '先在图书馆设备完成扫描。回到扫描文档，选择要保存的原文件，再选一次保存文件夹。过期的扫描件不能下载。',
  ),
  AiGuideCommand.widgetHelp: (
    source: '日程与待办 · 桌面卡片与小组件',
    scope: 'Android、iOS 17 及以上与 HarmonyOS',
    quote:
        '卡片内容按账号加密保存在本机，跟随系统深浅色外观。还没有内容时先打开 UBAA 载入安排；退出登录或切换账号后，原账号的卡片内容会被清除。',
  ),
  AiGuideCommand.hubHelp: (
    source: '课程 · 查看一门课',
    scope: '学习页的本学期课程',
    quote: '点课程名进入课程主页。同一教务课程代码的多个 SPOC 教学班放在一起。只有 SPOC 记录的课程也能打开，页面会说明未关联课表。',
  ),
  AiGuideCommand.dropHelp: (
    source: '博雅课程 · 退选',
    scope: '本科生博雅课程，具体截止时间见当期课程详情',
    quote: '退选后名额可能被他人选走，无法保证再次选上。超过退选截止时间后不能退选。',
  ),
  AiGuideCommand.signinHelp: (
    source: '每日课程 · 使用步骤',
    scope: '当天课程，有有效在线签到目标时',
    quote: '“上课”在校园时间课前 10 分钟至下课时开放，含起止时刻。',
  ),
  AiGuideCommand.courseHelp: (
    source: 'SPOC 作业 · 注意事项',
    scope: '当前 SPOC 文件提交入口',
    quote: '作业详情显示“提交作业”时，可以选择文件，核对作业名和文件名后确认提交。其他提交方式请使用学校 SPOC 平台。',
  ),
  AiGuideCommand.replayHelp: (
    source: 'SPOC 作业 · 课堂直录播',
    scope: '学校已提供回放的节次',
    quote: '逐字稿随播放位置更新，可以搜索或点句跳转。摘要包含总结、关键词和问答。逐字稿和摘要由学校平台自动生成，可能不准确。',
  ),
  AiGuideCommand.judgeHelp: (
    source: '希冀作业 · 注意事项',
    scope: '希冀平台作业',
    quote: 'UBAA 只提供查询，提交作业请到学校希冀平台。',
  ),
  AiGuideCommand.driveHelp: (
    source: '北航云盘 · 注意事项',
    scope: '北航云盘',
    quote:
        '北航云盘固定使用直连（Direct），不走 WebVPN。在校外无法打开时，需连接校园网后使用，不能把 WebVPN 登录成功当作云盘已经可用。',
  ),
  AiGuideCommand.agendaHelp: (
    source: '日程与待办 · 导出日历',
    scope: '本机导出的 ICS 日历',
    quote: '导出文件是当时内容的快照，之后不会随 UBAA 自动更新。时间未定的事项不会导出。',
  ),
  AiGuideCommand.examHelp: (
    source: '课表与考试 · 注意事项',
    scope: '学期课表与考试，具体时间以学校通知为准',
    quote: '调课、补考和临时通知可能还没同步到学校系统，重要安排请同时核对学校通知。',
  ),
  AiGuideCommand.ihomeHelp: (
    source: 'iHome · 注意事项',
    scope: '应用内的 iHome 服务',
    quote: 'UBAA 不提供新建诉求、提交评价、评论或附件预览，这些操作请到学校 iHome 平台。',
  ),
  AiGuideCommand.networkHelp: (
    source: '登录与连接方式 · 自动连接方式',
    scope: '应用自动选路，直连限定服务例外',
    quote: '应用会按当前校园网可达性，对已知校外仅通过 WebVPN 访问的系统优先尝试 WebVPN，其余业务优先尝试直连。',
  ),
  AiGuideCommand.cacheHelp: (
    source: '日程与待办 · 数据保存',
    scope: '本机学校业务缓存与个人日程',
    quote: '日程单独保存在本机，清理缓存不会删除日程，“退出并清除本机数据”也会保留日程。',
  ),
};

AiToolCard guideReference(AiGuidePlan plan, {String query = ''}) {
  if (plan.command == AiGuideCommand.publicCampus) {
    return publicCampusSearch(query);
  }
  final entry = _guide[plan.command];
  if (entry != null) {
    return AiToolCard(
      title: plan.command.label,
      range: '${entry.scope} · UBAA 应用说明，不是校规，不限定学期',
      rows: [(title: '原文', timing: entry.quote, location: null, source: null)],
      coverage: ['来源：UBAA · ${entry.source}'],
      unknown: false,
    );
  }
  if (plan.command == AiGuideCommand.bellTimes) {
    final times = scheduleSectionTimes(
      courses: const [],
    ).where((t) => plan.section == null || t.section == plan.section);
    return AiToolCard(
      title: '校历作息',
      range: '2026—2027 学年 · 常规课表第 1–14 节',
      rows: [
        for (final t in times)
          (
            title: '第${t.section}节',
            timing: '${t.start}–${t.end}',
            location: null,
            source: null,
          ),
      ],
      coverage: const ['来源：2026—2027 学年校历（维护者确认的作息表）'],
      unknown: times.isEmpty,
      note: times.isEmpty ? '所问节次超出校历范围，无法核实。' : '历史学期、特殊课程和临时调课请核对课程详情或学校通知。',
    );
  }
  return const AiToolCard(
    title: '未找到适用的公开依据',
    range: '校历、校方公开资料及应用说明',
    rows: [],
    coverage: [],
    unknown: true,
    note: '无法核实该规定、学期或适用对象，请查看学校正式通知。',
  );
}

Iterable<AiGuideCommand> get publicGuideTopics => _guide.keys;
