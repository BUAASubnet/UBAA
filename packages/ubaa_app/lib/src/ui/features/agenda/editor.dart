import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable, setEquals;
import 'package:ubaa_app/domain.dart';
import 'format.dart';
import '../../shared/dialogs/form_page.dart';
import '../../theme.dart' show UbaaTheme;

/// 本页受控的中文输入校验异常，避免底层 FormatException 英文正文暴露给用户。
final class _AgendaInputException implements Exception {
  const _AgendaInputException(this.message);
  final String message;
}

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
    this.courseHub,
  });
  final AgendaService service;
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

  /// 全天事项在底层使用次日零点排他结束；编辑回显时减一天展示包含式结束日期。
  String _initialEndTime(AgendaContent? content, DateTime fallback) {
    final rawEnd = content?.end;
    if (rawEnd == null) return initialTime(null, fallback);
    if (content?.allDay == true) {
      final endDate = agendaValue(rawEnd);
      if (endDate != null) {
        final inclusive = DateTime(
          endDate.year,
          endDate.month,
          endDate.day - 1,
        );
        final startDate = agendaValue(content?.start);
        final startDay = startDate == null
            ? null
            : DateTime(startDate.year, startDate.month, startDate.day);
        final safe = startDay != null && inclusive.isBefore(startDay)
            ? startDay
            : inclusive;
        return initialTime(null, safe);
      }
    }
    return initialTime(rawEnd, fallback);
  }

  DateTime? _tryParseField(String key) {
    final text = _fields[key]?.text.trim();
    if (text == null || text.isEmpty) return null;
    return DateTime.tryParse(text.replaceFirst(' ', 'T'));
  }

  void _syncEndAfterStartChange(DateTime oldStart, DateTime nextStart) {
    final endController = _fields['end'];
    final currentEnd = _tryParseField('end');
    if (endController == null || currentEnd == null) return;
    if (_allDay) {
      final startDay = DateTime(nextStart.year, nextStart.month, nextStart.day);
      final endDay = DateTime(
        currentEnd.year,
        currentEnd.month,
        currentEnd.day,
      );
      if (startDay.isAfter(endDay)) {
        final adjusted = DateTime(
          startDay.year,
          startDay.month,
          startDay.day,
          currentEnd.hour,
          currentEnd.minute,
        );
        endController.text = initialTime(null, adjusted);
      }
    } else if (!currentEnd.isAfter(nextStart)) {
      final span = currentEnd.difference(oldStart);
      final adjusted = nextStart.add(
        span > Duration.zero ? span : const Duration(hours: 1),
      );
      endController.text = initialTime(null, adjusted);
    }
  }

  void _toggleAllDay(bool next) {
    setState(() {
      _allDay = next;
      final start = _tryParseField('start');
      final end = _tryParseField('end');
      if (start == null || end == null) return;
      if (next) {
        final startDay = DateTime(start.year, start.month, start.day);
        final endDay = DateTime(end.year, end.month, end.day);
        if (endDay.isBefore(startDay)) {
          _fields['end']!.text = initialTime(
            null,
            DateTime(startDay.year, startDay.month, startDay.day),
          );
        }
      } else if (!end.isAfter(start)) {
        _fields['end']!.text = initialTime(
          null,
          start.add(const Duration(hours: 1)),
        );
      }
    });
  }

  static final _dateTimeInputPattern = RegExp(
    r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$',
  );

  DateTime parse(String key) {
    final value = _fields[key]!.text.trim();
    final date = DateTime.tryParse(value.replaceFirst(' ', 'T'));
    if (date == null ||
        !_dateTimeInputPattern.hasMatch(value) ||
        initialTime(null, date) != value)
      throw const _AgendaInputException('时间格式应为 YYYY-MM-DD HH:mm');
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
    void write(DateTime v) => setState(() {
      final old = current();
      controller.text = initialTime(null, v);
      if (key == 'start') _syncEndAfterStartChange(old, v);
    });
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
            borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
            child: InkWell(
              key: key,
              borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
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
    if (error is _AgendaInputException) return error.message;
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
        final inclusiveEnd = DateTime(end.year, end.month, end.day);
        if (inclusiveEnd.isBefore(start)) {
          throw const _AgendaInputException('结束日期不能早于开始日期');
        }
        end = DateTime(
          inclusiveEnd.year,
          inclusiveEnd.month,
          inclusiveEnd.day + 1,
        );
      } else if (!end.isAfter(start)) {
        throw const _AgendaInputException('结束时间必须晚于开始时间');
      }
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
    if (_repeat != '不重复' && anchor == null) {
      throw const _AgendaInputException('重复待办需要截止时间');
    }
    if (_repeat == '按教学周') {
      final first = int.tryParse(field('first', '1').text.trim());
      final last = int.tryParse(field('last', '18').text.trim());
      if (first == null || last == null) {
        throw const _AgendaInputException('请输入有效的教学周数字');
      }
      final generated = await target.teachingWeekRule(
        TeachingWeekInput(
          monday: field('monday', '').text.trim(),
          first: first,
          last: last,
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
          if (day == null || agendaDate(day) != raw.trim() || anchor == null) {
            throw const _AgendaInputException('排除日期使用 YYYY-MM-DD，以逗号分隔');
          }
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

  List<Widget> _header() => [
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
            onChanged: _busy ? null : _toggleAllDay,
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
            '结束',
            _initialEndTime(content, now.add(const Duration(hours: 1))),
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
            onChanged: _busy ? null : (v) => setState(() => _pattern = v!),
          ),
          const SizedBox(height: 16),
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
            onChanged: _busy ? null : (v) => setState(() => _weekday = v!),
          ),
          const SizedBox(height: 16),
        ],
        if (_repeat != '不重复') text('skips', '跳过日期 / 假期（逗号分隔）', initialSkips),
      ],
      if (widget.courseHub != null || _courseKey != null) _courseField(),
      text('location', '地点', content?.location ?? ''),
      text('notes', '备注', content?.notes ?? '', lines: 5, minLines: 2),
      section([colorPicker()]),
    ];
    return Form(
      key: _form,
      child: UiFormScaffold(
        title: title,
        listKey: const ValueKey('agenda-editor-list'),
        hint: '时间均为北京时间',
        error: _error,
        canClose: !_busy,
        children: fields,
        secondary: uiInDialogPage(context)
            ? TextButton(
                onPressed: _busy ? null : () => Navigator.maybePop(context),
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
