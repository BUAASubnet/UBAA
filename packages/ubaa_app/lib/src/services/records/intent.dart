import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../business/job.dart' show businessDate, businessWindow, venueSpans;

import '../business/targets.dart' show RecordTarget;

part 'reference.dart';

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
  final RecordActions actions = {};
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

  static const _venues = {
    BridgeRecordTopic.venues,
    BridgeRecordTopic.hangzhouVenues,
  };

  static RecordScope? fromTask(BridgeTaskRecord item) {
    // 引用上一张卡查详情时必须声明实际资料主题，沿用该主题本轮的读取许可。
    if (item.topic == BridgeRecordTopic.previousDetail ||
        item.allTerms &&
            (item.topic != BridgeRecordTopic.grades || item.term != null))
      return null;
    if (item.row != null && item.topic != BridgeRecordTopic.previous) {
      if (item.extra != null ||
          item.page != null ||
          item.term != null ||
          item.day != null ||
          item.period != null ||
          item.allTerms)
        return null;
      return RecordScope(
        BridgeRecordTopic.previousDetail,
        filter: item.filter ?? '',
      );
    }
    final scope = RecordScope(
      item.topic,
      filter: item.filter ?? '',
      extra: item.extra ?? '',
      term: item.term ?? '',
      allTerms: item.allTerms,
      day: item.day,
      period: item.period,
      page: item.page ?? 1,
      explicitPage: item.page != null,
    );
    return scope._supports(item) ? scope : null;
  }

  bool _supports(BridgeTaskRecord q) {
    final k = kind;
    final time = period;
    const prints = {
      BridgeRecordTopic.printHistory,
      BridgeRecordTopic.copyHistory,
      BridgeRecordTopic.scanHistory,
    };
    const timed = {
      ..._venues,
      BridgeRecordTopic.boyaFit,
      BridgeRecordTopic.boya,
      BridgeRecordTopic.boyaChosen,
      BridgeRecordTopic.classroom,
      BridgeRecordTopic.seats,
      BridgeRecordTopic.rooms,
      BridgeRecordTopic.hangzhou,
    };
    const dated = {
      ...timed,
      ...prints,
      BridgeRecordTopic.libraries,
      BridgeRecordTopic.loans,
      BridgeRecordTopic.dueSoon,
      BridgeRecordTopic.overdue,
    };
    if ((q.day != null && day == null) || (day != null && !dated.contains(k)))
      return false;
    if (time != null) {
      if (!timed.contains(k)) return false;
      if (businessWindow(time) == null &&
          (!_venues.contains(k) || venueSpans(time) == null)) {
        return false;
      }
    }
    if ((q.row != null || q.card != null) &&
        k != BridgeRecordTopic.previous &&
        k != BridgeRecordTopic.previousDetail) {
      return false;
    }
    if (term.isNotEmpty &&
        k != BridgeRecordTopic.grades &&
        k != BridgeRecordTopic.health) {
      return false;
    }
    if (page < 1 ||
        q.page != null &&
            topic?.paged != true &&
            k != BridgeRecordTopic.boyaFit &&
            !prints.contains(k)) {
      return false;
    }
    if (extra.isNotEmpty &&
        (filter.isEmpty ||
            !{
              ..._venues,
              BridgeRecordTopic.libraries,
              BridgeRecordTopic.drive,
              BridgeRecordTopic.courseFiles,
              BridgeRecordTopic.classroom,
            }.contains(k)))
      return false;
    if (filter.isNotEmpty &&
        (topic != null &&
                topic!.hint == null &&
                !timed.contains(k) &&
                k != BridgeRecordTopic.health &&
                k != BridgeRecordTopic.notices ||
            prints.contains(k) ||
            k == BridgeRecordTopic.networkBalance ||
            k == BridgeRecordTopic.cloudSpace ||
            k == BridgeRecordTopic.loanCount ||
            k == BridgeRecordTopic.exerciseProgress)) {
      return false;
    }
    return true;
  }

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

typedef _Result = ({
  AiToolCard card,
  Map<int, RecordScope> links,
  RecordActions actions,
});

/// 只保留同一页面的上一轮本机展示，不序列化，不继承之前的许可或操作参数。
class RecordWindow {
  Object? _key;
  bool _calendarAccess = false;
  List<_Result> _cards = [];
  void clear() {
    _calendarAccess = false;
    _key = null;
    _cards = [];
  }

  RecordTurn begin(Object key, {bool calendarAccess = false}) {
    _calendarAccess = calendarAccess;
    final previous = _key == key ? _cards : const <_Result>[];
    _key = key;
    final cards = _cards = [];
    return RecordTurn._(
      previous,
      cards,
      () => identical(cards, _cards),
      () => _key == key && _calendarAccess,
    );
  }
}

class RecordTurn {
  RecordTurn._(
    this._previous,
    this._cards,
    this._valid,
    this.canRefreshCalendar,
  );
  // 跨轮复核只能使用当前轮许可，不能沿用推荐时的一次性授权。
  final bool Function() canRefreshCalendar;
  bool _taken = false;
  final bool Function() _valid;
  bool get current => _valid();
  final List<_Result> _previous, _cards;
  int _refSeq = 0;
  final Map<String, Map<BridgeAiBusiness, RecordTarget>> _refs = {};
  Map<int, String> _lastRefs = const {};
  Map<int, String> get lastRefs => _lastRefs;
  void clearRefs() {
    _refs.clear();
    _lastRefs = const {};
  }

  void consumeRef(String ref) {
    _refs.remove(ref);
  }

  void remember(AiToolCard card, RecordScope selection) {
    _cards.add((
      card: card,
      links: selection.links,
      actions: selection.actions,
    ));
    if (card.unknown || selection.actions.isEmpty) {
      _lastRefs = const {};
      return;
    }
    final assigned = <int, String>{};
    final indices = selection.actions.keys.toList()..sort();
    for (final index in indices) {
      final actions = selection.actions[index];
      if (actions == null || actions.isEmpty) continue;
      final ref = 'r${++_refSeq}';
      _refs[ref] = actions;
      assigned[index] = ref;
    }
    _lastRefs = assigned;
  }

  ({AiToolCard card, RecordScope? detail, RecordActions actions})? resolve(
    RecordScope scope,
    BridgeTaskRecord q,
  ) {
    if (!current) return null;
    final number = q.card;
    if (number != null && (number < 1 || number > _previous.length)) {
      return null;
    }
    final sources = number == null ? _previous : [_previous[number - 1]];
    final choices =
        <({AiToolCard card, RecordScope? detail, RecordActions actions})>[];
    for (final item in sources) {
      final source = item.card;
      final indexes = [
        for (final (i, r) in source.rows.indexed)
          if ((q.row == null || q.row == i + 1) &&
              scope.matches([r.title, r.timing, r.location, r.source]))
            i,
      ];
      if (indexes.isEmpty) continue;
      if (indexes.length > 1 &&
          (scope.filter.isEmpty ||
              q.topic == BridgeRecordTopic.previousDetail)) {
        return null;
      }
      final card = AiToolCard(
        title: source.title,
        range: '上一轮 · ${source.range}',
        rows: [for (final i in indexes) source.rows[i]],
        coverage: source.coverage,
        unknown: source.unknown,
        note: source.note,
      );
      choices.add((
        card: card,
        actions: {
          for (final (i, original) in indexes.indexed)
            i: ?item.actions[original],
        },
        detail: indexes.length == 1 ? item.links[indexes.single] : null,
      ));
    }
    return choices.singleOrNull;
  }
}
