import 'package:ubaa_app/src/services/assistant_types.dart';

import 'package:ubaa_domain/ubaa_domain.dart';

import '../business/period.dart' show businessDate, businessWindow;

/// 模型给出筛选条件，本机只接受对应资料源可以核实的字段。
class RecordScope {
  RecordScope(
    this.kind, {
    this.filter = '',
    this.extra = '',
    this.term = '',
    this.allTerms = false,
    this.page = 1,
    this.day,
    this.period,
    this.explicitPage = false,
    this.target,
  });
  final BridgeRecordTopic kind;
  // 这些定位值只来自本机清单，不属于模型参数。
  final ({String parent, String id, String title})? target;
  final keys = <int, Map<BridgeAiBusiness, Object>>{};

  bool Function()? canRefreshCalendar;
  bool nestedFiles = false;
  RecordScope fresh() =>
      RecordScope(
          kind,
          filter: filter,
          extra: extra,
          term: term,
          allTerms: allTerms,
          page: page,
          day: day,
          period: period,
          explicitPage: explicitPage,
          target: target,
        )
        ..canRefreshCalendar = canRefreshCalendar
        ..nestedFiles = nestedFiles;
  final links = <int, RecordScope>{};
  final String filter, extra, term;
  final int page;
  final bool explicitPage, allTerms;
  final String? day, period;
  AiReadTopic? get topic => AiReadTopic.values.asNameMap()[kind.name];
  FeatureId? get feature =>
      topic?.feature ??
      const {
        BridgeRecordTopic.boyaFit: FeatureId.bykc,
        BridgeRecordTopic.libraries: FeatureId.libbook,
        BridgeRecordTopic.venues: FeatureId.cgyy,
        BridgeRecordTopic.hangzhouVenues: FeatureId.hangzhouCgyy,
        BridgeRecordTopic.classroom: FeatureId.spoc,
        BridgeRecordTopic.courseFiles: FeatureId.spoc,
        BridgeRecordTopic.evaluation: FeatureId.evaluation,
        BridgeRecordTopic.signin: FeatureId.signin,
        BridgeRecordTopic.exerciseProgress: FeatureId.ygdk,
      }[kind];
  String get title =>
      topic?.label ??
      const {
        BridgeRecordTopic.boyaFit: '博雅与日程适配',
        BridgeRecordTopic.libraries: '图书馆余座',
        BridgeRecordTopic.venues: '北京场馆',
        BridgeRecordTopic.hangzhouVenues: '杭州场馆',
        BridgeRecordTopic.courseFiles: '课程资料',
        BridgeRecordTopic.classroom: '课堂直播与回放',
        BridgeRecordTopic.drive: '个人云盘',
        BridgeRecordTopic.cloudSpace: '云盘剩余容量',
        BridgeRecordTopic.loanCount: '借阅数量',
        BridgeRecordTopic.driveRoots: '文档库',
        BridgeRecordTopic.exerciseProgress: '阳光打卡进度',
        BridgeRecordTopic.driveTrash: '云盘回收站',
        BridgeRecordTopic.driveShares: '我的分享',
        BridgeRecordTopic.printDocuments: '待打印文件',
        BridgeRecordTopic.printScans: '扫描件',
        BridgeRecordTopic.printStations: '打印机状态',
        BridgeRecordTopic.printHistory: '打印记录',
        BridgeRecordTopic.copyHistory: '复印记录',
        BridgeRecordTopic.scanHistory: '扫描记录',
        BridgeRecordTopic.evaluation: '课程评教',
        BridgeRecordTopic.signin: '今日签到',
        BridgeRecordTopic.networkBalance: '网络余额',
        BridgeRecordTopic.traffic: '网络流量',
        BridgeRecordTopic.dueSoon: '即将到期的书',
        BridgeRecordTopic.overdue: '逾期借阅',
      }[kind]!;
  factory RecordScope.selected(AiRecordSelection s) => RecordScope(
    BridgeRecordTopic.values.byName(s.topic.name),
    filter: s.filter,
    term: s.term,
    page: s.page,
    explicitPage: true,
  );

  bool matches(Iterable<String?> fields) {
    final data = fields.whereType<String>().join(' ').toLowerCase();
    return '$filter $extra'
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .every(data.contains);
  }

  bool when({String? date, String? start, String? end}) {
    if (day != null && businessDate(date ?? start) != day) return false;
    if (period == null) return true;
    final range = businessWindow(period!);
    int? minute(String? raw) {
      if (raw == null) return null;
      final m = RegExp(r'(\d{1,2}:\d{2})').firstMatch(raw);
      return m == null ? null : businessWindow(m[1]!)?.from;
    }

    final from = minute(start);
    return range != null &&
        from != null &&
        from >= range.from &&
        from < range.to &&
        (range.end == null || range.end == minute(end));
  }
}
