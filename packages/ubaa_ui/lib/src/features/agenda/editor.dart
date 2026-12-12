import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable, setEquals;
import 'package:ubaa_domain/ubaa_domain.dart';
import 'format.dart';
import 'page/notice_sheet.dart';
import '../../shared/dialogs/form_page.dart';

/// 编辑器只收集校园时区输入，重复规则由 Core 校验和展开。
class AgendaEditor extends StatefulWidget {
  const AgendaEditor({
    super.key,
    required this.service,
    required this.isCurrent,
    this.item,
    this.occurrence,
    this.scope = AgendaEditScope.all,
    required this.now,
    required this.boundary,
    this.findConflicts,
    this.extractNotice,
    this.courseHub,
  });
  final AgendaService service;
  final AgendaNoticeExtractor? extractNotice;
  final bool Function() isCurrent;
  final AgendaItem? item;
  final AgendaOccurrence? occurrence;
  final AgendaEditScope scope;
  final DateTime now;
  final Widget Function(Widget) boundary;
  final Future<List<AgendaEntry>?> Function(AgendaContent)? findConflicts;
  final ValueListenable<CourseHubSnapshot>? courseHub;
  @override
  State<AgendaEditor> createState() => _AgendaEditorState();
}

class _AgendaEditorState extends State<AgendaEditor> {
  final _form = GlobalKey<FormState>();
  final _fields = <String, TextEditingController>{};
  TextEditingController field(String key, String initial) =>
      _fields.putIfAbsent(key, () => TextEditingController(text: initial));
  late AgendaKind _kind;
  late bool _allDay, _undated;
  String _repeat = '不重复';
  String _color = '#5B6FCB';
  String? _courseKey, _courseName;
  TeachingWeekPattern _pattern = TeachingWeekPattern.every;
  int _weekday = 1;
  bool _busy = false;
  String? _error;
  String get initialSkips =>
      widget.item?.exdates.map((v) => v.rfc3339.substring(0, 10)).join(',') ??
      '';
  Set<String> skipDates(String value) =>
      value.split(',').map((v) => v.trim()).where((v) => v.isNotEmpty).toSet();
  AgendaContent? get original => widget.scope == AgendaEditScope.all
      ? widget.item?.content
      : widget.occurrence?.content;
  @override
  void initState() {
    super.initState();
    _kind = original?.kind ?? AgendaKind.event;
    _allDay = original?.allDay ?? false;
    _undated =
        original != null &&
        original!.kind == AgendaKind.task &&
        original!.due == null;
    _color = original?.color ?? _color;
    final key = original?.courseKey?.trim();
    final name = original?.courseName?.trim();
    _courseKey = key == null || key.isEmpty ? null : key;
    _courseName = name == null || name.isEmpty ? null : name;
    if (widget.item?.rrule != null) _repeat = '自定义';
  }

  @override
  void dispose() {
    for (final controller in _fields.values) {
      controller.dispose();
    }
    super.dispose();
  }

  String initialTime(AgendaTime? value, DateTime fallback) => value == null
      ? '${agendaDate(fallback)} ${fallback.hour.toString().padLeft(2, '0')}:${fallback.minute.toString().padLeft(2, '0')}'
      : '${value.rfc3339.substring(0, 10)} ${value.rfc3339.substring(11, 16)}';
  static final _dateTimeInputPattern = RegExp(
    r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$',
  );

  DateTime parse(String key) {
    final value = _fields[key]!.text.trim();
    final date = DateTime.tryParse(value.replaceFirst(' ', 'T'));
    if (date == null ||
        !_dateTimeInputPattern.hasMatch(value) ||
        initialTime(null, date) != value)
      throw const FormatException('时间格式应为 YYYY-MM-DD HH:mm');
    return date;
  }

  Widget text(
    String key,
    String label,
    String initial, {
    int lines = 1,
    int? minLines,
    bool required = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextFormField(
      key: ValueKey('agenda-$key'),
      controller: field(key, initial),
      decoration: InputDecoration(labelText: label),
      maxLines: lines,
      minLines: minLines,
      validator: required
          ? (value) =>
                value == null || value.trim().isEmpty ? '请填写$label' : null
          : null,
    ),
  );
  static const _weekdays = ['一', '二', '三', '四', '五', '六', '日'];

  /// 日期/时间选择行：点按胶囊打开系统选择器，结果写回原有文本控制器，沿用既有解析与校验。
  Widget timeField(
    String key,
    String label,
    String initial, {
    bool dateOnly = false,
  }) {
    final controller = field(key, initial);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    DateTime current() =>
        DateTime.tryParse(controller.text.trim().replaceFirst(' ', 'T')) ??
        widget.now;
    void write(DateTime v) =>
        setState(() => controller.text = initialTime(null, v));
    Future<void> pickDate() async {
      final c = current();
      final picked = await showDatePicker(
        context: context,
        initialDate: c,
        firstDate: DateTime(2000),
        lastDate: DateTime(2100),
        builder: (_, child) => widget.boundary(child!),
      );
      if (picked == null || !mounted || !widget.isCurrent()) return;
      write(DateTime(picked.year, picked.month, picked.day, c.hour, c.minute));
    }

    Future<void> pickTime() async {
      final c = current();
      final picked = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: c.hour, minute: c.minute),
        builder: (context, child) => widget.boundary(
          MediaQuery(
            data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
            child: child!,
          ),
        ),
      );
      if (picked == null || !mounted || !widget.isCurrent()) return;
      write(DateTime(c.year, c.month, c.day, picked.hour, picked.minute));
    }

    Widget pill(String text, VoidCallback? onTap, String semantics, Key key) =>
        Semantics(
          button: true,
          label: '$label$semantics',
          excludeSemantics: true,
          child: Material(
            color: colors.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              key: key,
              borderRadius: BorderRadius.circular(10),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Text(
                  text,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        );
    final v = current();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        overflowAlignment: OverflowBarAlignment.end,
        spacing: 12,
        overflowSpacing: 8,
        children: [
          Text(label, style: theme.textTheme.bodyLarge),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              pill(
                '${v.month}月${v.day}日 周${_weekdays[v.weekday - 1]}',
                _busy ? null : pickDate,
                '日期',
                ValueKey('agenda-$key-date'),
              ),
              if (!dateOnly)
                pill(
                  '${v.hour.toString().padLeft(2, '0')}:${v.minute.toString().padLeft(2, '0')}',
                  _busy ? null : pickTime,
                  '时间',
                  ValueKey('agenda-$key-time'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget section(List<Widget> children) => UiFormSection(children: children);

  static const _colors = {
    '#5B6FCB': '蓝紫',
    '#30856A': '绿色',
    '#C77A29': '橙色',
    '#BA4F65': '玫红',
  };

  /// 颜色直接以色块选择，比下拉列表少一步，也能一眼看到效果。
  Widget colorPicker() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final options = {
      ..._colors,
      if (!_colors.containsKey(_color)) _color: '原颜色',
    };
    Color parse(String hex) => Color(
      int.tryParse(hex.substring(1), radix: 16) ?? 0x5B6FCB,
    ).withValues(alpha: 1);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(child: Text('颜色', style: theme.textTheme.bodyLarge)),
          for (final MapEntry(key: hex, value: name) in options.entries)
            Semantics(
              button: true,
              selected: hex == _color,
              label: '颜色$name',
              excludeSemantics: true,
              child: Tooltip(
                message: name,
                child: InkResponse(
                  radius: 20,
                  onTap: _busy ? null : () => setState(() => _color = hex),
                  child: Container(
                    width: 36,
                    height: 36,
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        width: 2,
                        color: hex == _color
                            ? colors.onSurface
                            : Colors.transparent,
                      ),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: parse(hex),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> save() async {
    if (!_form.currentState!.validate() || _busy || !widget.isCurrent()) return;
    final target = widget.service;
    final targetGeneration = target.accountGeneration;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final draft = await _buildDraft(target);
      if (draft == null || !mounted || !widget.isCurrent()) return;
      if (!await _confirmConflicts(draft.content)) return;
      if (!mounted ||
          !widget.isCurrent() ||
          target != widget.service ||
          targetGeneration != target.accountGeneration)
        return;
      await _writeDraft(target, draft);
      if (mounted && widget.isCurrent()) Navigator.pop(context, true);
    } on Object catch (error) {
      if (mounted && widget.isCurrent()) {
        setState(() => _error = _saveError(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _saveError(Object error) {
    if (error is FormatException) return error.message.toString();
    if (error case AgendaException(failure: AgendaFailure.invalidInput)) {
      return '时间或重复规则无效，请检查后保存';
    }
    if (error case AgendaException(failure: AgendaFailure.superseded)) {
      return '登录状态或网络已变化，请刷新后再试';
    }
    return '保存失败，原事项保持，请重试';
  }

  Future<AgendaDraft?> _buildDraft(AgendaService target) async {
    DateTime? start, end, due;
    if (_kind == AgendaKind.event) {
      start = parse('start');
      end = parse('end');
      if (_allDay) {
        start = DateTime(start.year, start.month, start.day);
        end = DateTime(end.year, end.month, end.day);
      }
      if (!end.isAfter(start)) throw const FormatException('结束时间必须晚于开始时间');
    } else if (!_undated) {
      due = parse('due');
    }
    var anchor = start ?? due;
    String? rule = switch (_repeat) {
      '每天' => 'FREQ=DAILY',
      '每周' => 'FREQ=WEEKLY',
      '工作日' => 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR',
      '自定义' => field('rule', widget.item?.rrule ?? '').text.trim(),
      _ => null,
    };
    final exclusions = <AgendaTime>[];
    if (_repeat != '不重复' && anchor == null)
      throw const FormatException('重复待办需要截止时间');
    if (_repeat == '按教学周') {
      final generated = await target.teachingWeekRule(
        TeachingWeekInput(
          monday: field('monday', '').text.trim(),
          first: int.parse(field('first', '1').text),
          last: int.parse(field('last', '18').text),
          pattern: _pattern,
          weekday: _weekday,
          hour: anchor!.hour,
          minute: anchor.minute,
          second: 0,
          skips: field('skips', '').text
              .split(',')
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList(),
        ),
      );
      if (!mounted || !widget.isCurrent()) return null;
      rule = generated.rrule;
      exclusions.addAll(generated.exdates);
      final next = agendaValue(generated.start)!;
      if (start != null) {
        end = next.add(end!.difference(start));
        start = next;
      } else {
        due = next;
      }
      anchor = next;
    } else if (_repeat != '不重复') {
      final skips = field('skips', '').text.trim();
      if (skips.isNotEmpty)
        for (final raw in skips.split(',')) {
          final day = DateTime.tryParse(raw.trim());
          if (day == null || agendaDate(day) != raw.trim() || anchor == null)
            throw const FormatException('排除日期使用 YYYY-MM-DD，以逗号分隔');
          exclusions.add(
            agendaTime(
              DateTime(
                day.year,
                day.month,
                day.day,
                anchor.hour,
                anchor.minute,
              ),
            ),
          );
        }
    }
    final content = AgendaContent(
      kind: _kind,
      title: field('title', '').text.trim(),
      location: field('location', '').text.trim(),
      notes: field('notes', '').text.trim(),
      color: _color,
      courseKey: _courseKey,
      courseName: _courseName,
      allDay: _kind == AgendaKind.event && _allDay,
      start: start == null ? null : agendaTime(start),
      end: end == null ? null : agendaTime(end),
      due: due == null ? null : agendaTime(due),
    );
    return AgendaDraft(
      content: content,
      rrule: rule?.isEmpty == true ? null : rule,
      exdates: exclusions,
    );
  }

  Future<bool> _confirmConflicts(AgendaContent content) async {
    final findConflicts = widget.findConflicts;
    if (findConflicts == null) return true;
    final conflicts = await findConflicts(content);
    if (conflicts == null || !mounted || !widget.isCurrent()) return false;
    if (conflicts.isEmpty) return true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => widget.boundary(
        AlertDialog(
          title: const Text('与课程时间冲突'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('这个时间与以下课程冲突，仍要保存吗？'),
                for (final course in conflicts)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      '${agendaTitle(course)} · ${agendaWhen(course)}',
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('返回修改'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('仍然保存'),
            ),
          ],
        ),
      ),
    );
    return confirmed == true;
  }

  Future<void> _writeDraft(AgendaService target, AgendaDraft draft) async {
    final now = agendaTime(campusDate(clock.now()));
    if (widget.item == null) {
      await target.create(draft, now);
    } else if (_repeat != '按教学周' &&
        (_repeat == '自定义' || draft.rrule != null) &&
        setEquals(
          skipDates(field('skips', initialSkips).text),
          skipDates(initialSkips),
        )) {
      // 未修改的例外随系列一起由 Core 平移或拆分。
      await target.edit(
        widget.item!.id,
        widget.scope,
        widget.occurrence == null ? null : recurrenceAt(widget.occurrence!),
        draft.content,
        draft.rrule,
        now,
      );
    } else {
      await target.editDraft(
        widget.item!.id,
        widget.scope,
        widget.occurrence == null ? null : recurrenceAt(widget.occurrence!),
        draft,
        now,
      );
    }
  }

  Widget _courseField() {
    final source = widget.courseHub;
    if (source == null) return _buildCourseDropdown(const []);
    return ValueListenableBuilder<CourseHubSnapshot>(
      valueListenable: source,
      builder: (_, snapshot, _) => _buildCourseDropdown(snapshot.courses),
    );
  }

  Widget _buildCourseDropdown(List<CourseHubCourse> courses) {
    final seen = <String>{};
    final items = <DropdownMenuItem<String?>>[
      const DropdownMenuItem<String?>(value: null, child: Text('不关联课程')),
    ];
    for (final course in courses) {
      if (!seen.add(course.key)) continue;
      items.add(
        DropdownMenuItem<String?>(
          value: course.key,
          child: Text(course.name, overflow: TextOverflow.ellipsis),
        ),
      );
    }
    if (_courseKey != null && !seen.contains(_courseKey)) {
      items.add(
        DropdownMenuItem<String?>(
          value: _courseKey,
          child: Text(
            _courseName ?? _courseKey!,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: DropdownButtonFormField<String?>(
        key: const ValueKey('agenda-editor-course'),
        initialValue: _courseKey,
        isExpanded: true,
        decoration: const InputDecoration(labelText: '关联课程'),
        items: items,
        onChanged: _busy
            ? null
            : (value) => setState(() {
                _courseKey = value;
                _courseName = value == null
                    ? null
                    : (courses.where((c) => c.key == value).firstOrNull?.name ??
                          _courseName);
              }),
      ),
    );
  }

  Future<void> _fromNotice() async {
    final target = widget.service;
    final generation = target.accountGeneration;
    bool current() =>
        mounted &&
        widget.item == null &&
        widget.extractNotice != null &&
        widget.isCurrent() &&
        target == widget.service &&
        generation == target.accountGeneration;
    if (_busy || !current()) return;
    final content = await showAgendaNoticeSheet(
      context,
      boundary: widget.boundary,
      isCurrent: current,
      extract: (notice) => widget.extractNotice!(notice),
    );
    if (content == null || !current()) return;
    setState(() {
      _error = null;
      _kind = content.kind;
      _allDay = content.allDay;
      _undated = _kind == AgendaKind.task && content.due == null;
      field('title', '').text = content.title;
      field('location', '').text = content.location ?? '';
      if (content.notes case final notes?) field('notes', '').text = notes;
      for (final (key, time) in [
        ('start', content.start),
        ('end', content.end),
        ('due', content.due),
      ]) {
        if (agendaValue(time) case final value?) {
          field(key, '').text = initialTime(null, value);
        }
      }
    });
  }

  List<Widget> _header() => [
    if (widget.item == null && widget.extractNotice != null)
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: OutlinedButton.icon(
          onPressed: _busy || !widget.isCurrent() ? null : _fromNotice,
          icon: const Icon(Icons.auto_awesome_outlined),
          label: const Text('从通知提取'),
        ),
      ),
    SegmentedButton<AgendaKind>(
      showSelectedIcon: false,
      segments: const [
        ButtonSegment(value: AgendaKind.event, label: Text('日程')),
        ButtonSegment(value: AgendaKind.task, label: Text('待办')),
      ],
      selected: {_kind},
      onSelectionChanged: _busy
          ? null
          : (v) => setState(() => _kind = v.single),
    ),
    const SizedBox(height: 20),
  ];

  @override
  Widget build(BuildContext context) {
    final now = widget.now;
    final content = original;
    final single =
        widget.item?.rrule != null &&
        widget.scope == AgendaEditScope.thisOccurrence;
    final title = widget.item == null ? '新建事项' : '编辑事项';
    final fields = <Widget>[
      ..._header(),
      text('title', '标题', content?.title ?? '', required: true),
      if (_kind == AgendaKind.event)
        section([
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('全天'),
            value: _allDay,
            onChanged: _busy ? null : (v) => setState(() => _allDay = v),
          ),
          const Divider(height: 1),
          timeField(
            'start',
            '开始',
            initialTime(content?.start, now),
            dateOnly: _allDay,
          ),
          timeField(
            'end',
            _allDay ? '结束（次日零点）' : '结束',
            initialTime(content?.end, now.add(const Duration(hours: 1))),
            dateOnly: _allDay,
          ),
        ])
      else
        section([
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('无日期待办'),
            value: _undated,
            onChanged: _busy ? null : (v) => setState(() => _undated = v),
          ),
          if (!_undated) ...[
            const Divider(height: 1),
            timeField(
              'due',
              '截止',
              initialTime(content?.due, now.add(const Duration(hours: 1))),
            ),
          ],
        ]),
      if (!single) ...[
        DropdownButtonFormField<String>(
          initialValue: _repeat,
          decoration: const InputDecoration(labelText: '重复'),
          items: [
            for (final s in ['不重复', '每天', '每周', '工作日', '按教学周', '自定义'])
              DropdownMenuItem(value: s, child: Text(s)),
          ],
          onChanged: _busy ? null : (v) => setState(() => _repeat = v!),
        ),
        const SizedBox(height: 16),
        if (_repeat == '自定义')
          text(
            'rule',
            'RRULE（如 FREQ=MONTHLY;BYMONTHDAY=15）',
            widget.item?.rrule ?? '',
          ),
        if (_repeat == '按教学周') ...[
          text(
            'monday',
            '第一教学周周一（YYYY-MM-DD）',
            agendaDate(now.subtract(Duration(days: now.weekday - 1))),
          ),
          Row(
            children: [
              Expanded(child: text('first', '开始教学周', '1')),
              const SizedBox(width: 12),
              Expanded(child: text('last', '结束教学周', '18')),
            ],
          ),
          DropdownButtonFormField<TeachingWeekPattern>(
            initialValue: _pattern,
            decoration: const InputDecoration(labelText: '教学周范围'),
            items: const [
              DropdownMenuItem(
                value: TeachingWeekPattern.every,
                child: Text('每周'),
              ),
              DropdownMenuItem(
                value: TeachingWeekPattern.odd,
                child: Text('单周'),
              ),
              DropdownMenuItem(
                value: TeachingWeekPattern.even,
                child: Text('双周'),
              ),
            ],
            onChanged: (v) => setState(() => _pattern = v!),
          ),
          DropdownButtonFormField<int>(
            initialValue: _weekday,
            decoration: const InputDecoration(labelText: '星期'),
            items: [
              for (var d = 1; d <= 7; d++)
                DropdownMenuItem(
                  value: d,
                  child: Text('星期${'一二三四五六日'[d - 1]}'),
                ),
            ],
            onChanged: (v) => setState(() => _weekday = v!),
          ),
        ],
        if (_repeat != '不重复') text('skips', '跳过日期 / 假期（逗号分隔）', initialSkips),
      ],
      if (widget.courseHub != null || _courseKey != null) _courseField(),
      text('location', '地点', content?.location ?? ''),
      text('notes', '备注', content?.notes ?? '', lines: 5, minLines: 2),
      section([colorPicker()]),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
    ];
    return Form(
      key: _form,
      child: UiFormScaffold(
        title: title,
        listKey: const ValueKey('agenda-editor-list'),
        hint: '时间均为北京时间',
        error: _error,
        children: fields,
        secondary: uiInDialogPage(context)
            ? TextButton(
                onPressed: () => Navigator.maybePop(context),
                child: const Text('取消'),
              )
            : null,
        primary: FilledButton(
          key: const ValueKey('agenda-editor-save'),
          onPressed: _busy || !widget.isCurrent() ? null : save,
          child: Text(_busy ? '保存中…' : '保存事项'),
        ),
      ),
    );
  }
}
