part of 'chat_task.dart';

final _when = DateFormat('yyyy-MM-dd HH:mm');
String _fetched(int ms) =>
    _when.format(campusDate(DateTime.fromMillisecondsSinceEpoch(ms)));
String _at(AgendaTime time) => _when.format(agendaValue(time)!);
String _timeRange(AgendaTime? start, AgendaTime? end) {
  if (start == null) return end == null ? '' : '截至 ${_at(end)}';
  final from = _at(start);
  if (end == null) return from;
  final to = _at(end);
  return '$from – ${from.substring(0, 10) == to.substring(0, 10) ? to.substring(11) : to}';
}

String _agendaDetails(AgendaContent item) => [
  item.title,
  if (item.due case final due?) '截止 ${_at(due)}',
  if (item.start != null) _timeRange(item.start, item.end),
  if (item.allDay) '全天',
  ?item.location,
  ?item.notes,
].join('\n');

String _rowDetails(AiTaskRow row, {bool loan = false}) => [
  if (row.notArranged) '尚未排期',
  if (row.date != null && row.start == null)
    loan ? '应还 ${row.date}' : row.date!,
  if (row.start != null || row.end != null) _timeRange(row.start, row.end),
  if (row.remaining case final n?) '剩余续借 $n 次',
  if (row.available case final available?) available ? '可预约' : '不可预约',
  ?row.restriction,
].join(' · ');

String _coverage(AiTaskCoverage status) => switch (status) {
  AiTaskCoverage.complete => '完整',
  AiTaskCoverage.partial => '仅部分数据',
  AiTaskCoverage.stale => '资料已过期',
  AiTaskCoverage.failed => '未能读取',
  AiTaskCoverage.unsupported => '当前条件下无法查询',
};

String _source(AiTaskEvidence evidence) => [
  switch (evidence.source) {
    AiTaskSource.schedule => '课表',
    AiTaskSource.exam => '考试',
    AiTaskSource.spoc => 'SPOC',
    AiTaskSource.judge => '希冀',
    AiTaskSource.personal => '个人日程',
    AiTaskSource.cgyy => '场馆预约',
  },
  switch (evidence.origin) {
    AiTaskOrigin.online => '在线',
    AiTaskOrigin.cache => '缓存',
    AiTaskOrigin.local => '本机',
    AiTaskOrigin.missing => '缺失',
  },
  _coverage(evidence.coverage),
  if (evidence.route case final route?) route.label,
  if (evidence.verifiedAtMs case final ms?) '核实于 ${_fetched(ms)}',
].join(' · ');

String _finding(AiTaskFinding finding) => switch (finding) {
  AiTaskFinding.eligible => '符合条件',
  AiTaskFinding.sameDay => '恰在截止日当天',
  AiTaskFinding.later => '晚于截止日',
  AiTaskFinding.ineligible => '不符合条件',
  AiTaskFinding.unknown => '资料不足，无法判断',
  AiTaskFinding.excluded => '已排除',
  AiTaskFinding.unavailable => '不可用',
  AiTaskFinding.restricted => '受限',
  AiTaskFinding.outsideWindow => '不在指定时段',
  AiTaskFinding.conflict => '时间冲突',
};

(String, AiGuideCommand) _readPage(AiTaskRead kind) => switch (kind) {
  AiTaskRead.exams => ('考试', AiGuideCommand.exam),
  AiTaskRead.schedule => ('课表', AiGuideCommand.schedule),
  AiTaskRead.busy => ('已占用时段', AiGuideCommand.agenda),
  AiTaskRead.free => ('空闲时段', AiGuideCommand.agenda),
  AiTaskRead.loans => ('当前借阅', AiGuideCommand.loans),
  AiTaskRead.venues => ('场地与时段', AiGuideCommand.venues),
};

String _rowSummary(
  List<AiTaskRow> rows,
  bool loan,
  AiTaskCoverage? coverage, [
  Map<String, AiTaskFinding> findings = const {},
]) {
  if (rows.isEmpty) {
    return coverage == AiTaskCoverage.complete ? '本次没有匹配记录' : '暂无可核实的记录';
  }
  return [
    for (final row in rows)
      [
        row.title,
        _rowDetails(row, loan: loan),
        if (findings[row.reference] case final finding?) _finding(finding),
      ].where((part) => part.isNotEmpty).join(' · '),
  ].join('\n');
}

Widget _inlineCard(
  String title,
  List<Widget> children, {
  Key? key,
  String Function()? summary,
}) => Card.outlined(
  key: key,
  margin: const EdgeInsets.only(bottom: 12),
  child: Padding(
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            if (summary != null)
              ChatCopy(
                '卡片摘要',
                () => [title, summary()].where((s) => s.isNotEmpty).join('\n'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        ...children,
      ],
    ),
  ),
);

Widget _rows(
  List<AiTaskRow> rows, {
  required bool loan,
  required AiTaskCoverage? coverage,
  Map<String, AiTaskFinding> findings = const {},
  VoidCallback? open,
}) {
  if (rows.isEmpty) {
    return Text(_rowSummary(rows, loan, coverage));
  }
  Widget entry(AiTaskRow row) {
    final details = _rowDetails(row, loan: loan);
    final finding = findings[row.reference];
    return InkWell(
      onTap: open,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(row.title),
                  if (details.isNotEmpty) Text(details),
                  if (finding != null) Text(_finding(finding)),
                ],
              ),
            ),
            if (open != null) const Icon(Icons.chevron_right, size: 18),
          ],
        ),
      ),
    );
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ...rows.take(3).map(entry),
      if (rows.length > 3)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text('另有 ${rows.length - 3} 条'),
          children: rows.skip(3).map(entry).toList(),
        ),
    ],
  );
}

extension _SourceCards on ChatTaskPanel {
  List<Widget> _sources(AiTaskDelivery data) {
    final summary = data.summary;
    return [
      if (summary.nextExamStart case final start?)
        Text('下一场考试：${_at(start)}')
      else if (summary.nextExam case final date?)
        Text('下一场考试：$date'),
      if (summary.boundary case final date?) Text('比较截止日：$date'),
      for (final card in data.cards) _readCard(card, summary),
    ];
  }

  Widget _readCard(AiTaskCard card, AiTaskSummary summary) {
    final (title, command) = _readPage(card.kind);
    final open = openOriginal(command);
    final loan = card.kind == AiTaskRead.loans;
    final findings = loan ? summary.loans : summary.venues;
    final source = [
      if (card.resolvedRoute case final route?) route.label,
      if (card.fetchedAtMs case final ms?) '获取于 ${_fetched(ms)}',
    ].join(' · ');
    return _inlineCard(
      '$title · ${_coverage(card.coverage)}',
      [
        if (source.isNotEmpty) Text(source),
        if (card.sources.isNotEmpty) Text(card.sources.map(_source).join('\n')),
        _rows(
          card.rows,
          loan: loan,
          coverage: card.coverage,
          open: open,
          findings: findings,
        ),
        if (loan && card.coverage == AiTaskCoverage.unsupported)
          const Text('借阅查询需要校园网直连。'),
        if (open != null && card.rows.isEmpty)
          TextButton(onPressed: open, child: const Text('去原页查看')),
      ],
      key: ValueKey(card.queryId),
      summary: () => [
        if (source.isNotEmpty) source,
        ...card.sources.map(_source),
        _rowSummary(card.rows, loan, card.coverage, findings),
      ].join('\n'),
    );
  }
}
