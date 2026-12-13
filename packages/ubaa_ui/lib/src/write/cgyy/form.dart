import '../../shared/dialogs/scope_boundary.dart';
import 'dart:async';
import '../../shared/loading.dart' show LoadingGlyph;
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/error_card.dart' show FriendlyErrorCard;
import 'draft.dart' show CgyyFormContext, CgyyFormDraft;
import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/sheet.dart' show showUiSheet, UiSheetBody;
part 'fields.dart';

Future<CgyySubmitInput?> uiCollectCgyyReservation(
  BuildContext context,
  CgyyReserveAction target,
  List<CgyyReserveAction> availableActions, {
  CgyyFormContext? formContext,
  List<CgyyReserveAction>? initialSelection,
  String? selectionLabel,
  Map<String, String> actionLabels = const {},
}) async {
  final data = formContext ?? CgyyFormContext(draft: CgyyFormDraft());
  final generation = data.draft.generation;
  final result = await showUiPage<CgyySubmitInput>(
    context,
    builder: (_) => UiScopeBoundary.wrap(
      data.generationSignal,
      _CgyyReservationForm(
        target: target,
        availableActions: availableActions,
        data: data,
        initialSelection: initialSelection,
        selectionLabel: selectionLabel,
        actionLabels: actionLabels,
      ),
    ),
  );
  final valid = generation == data.draft.generation;
  if (formContext == null) data.draft.dispose();
  return valid ? result : null;
}

class _CgyyReservationForm extends StatefulWidget {
  const _CgyyReservationForm({
    required this.target,
    required this.availableActions,
    required this.data,
    this.initialSelection,
    this.selectionLabel,
    this.actionLabels = const {},
  });
  final CgyyReserveAction target;
  final List<CgyyReserveAction> availableActions;
  final CgyyFormContext data;
  final List<CgyyReserveAction>? initialSelection;
  final String? selectionLabel;

  /// 时段的可读名称（研讨室名与时间），按 [uiCgyyActionKey] 索引。
  final Map<String, String> actionLabels;
  @override
  State<_CgyyReservationForm> createState() => _CgyyReservationFormState();
}

class _CgyyReservationFormState extends State<_CgyyReservationForm> {
  late final CgyyFormDraft draft = widget.data.draft;
  late final int generation;
  late final phone = TextEditingController(text: draft.phone),
      theme = TextEditingController(text: draft.theme),
      people = TextEditingController(text: draft.people ?? '1'),
      content = TextEditingController(text: draft.content),
      joiners = TextEditingController(text: draft.joiners);
  late final actionsByKey = <String, CgyyReserveAction>{
    for (final a in [widget.target, ...widget.availableActions])
      uiCgyyActionKey(a): a,
  };
  late final selected = <String>{
    for (final a in widget.initialSelection ?? [widget.target])
      uiCgyyActionKey(a),
  };
  List<CgyyPurposePresentation> options = [];
  bool loading = false;
  UiError? loadError;
  ConnectionMode? purposeRoute;
  String? error;
  int? _defaultPurpose;
  bool _submitted = false;
  bool _submitting = false;
  bool _purposeChosen = false;

  @override
  void initState() {
    super.initState();
    generation = draft.generation;
    _purposeChosen = draft.purpose != null;
    draft.addListener(_invalidate);
    unawaited(_loadPurposes(false));
    unawaited(_loadDefaults());
  }

  Future<void> _loadDefaults() async {
    final load = widget.data.loadDefaults;
    if (load == null) return;
    CgyyReservationDefaults? value;
    try {
      value = await load();
    } on Object {
      return; // 记忆读取失败只影响默认值，不阻断预约。
    }
    if (!mounted || generation != draft.generation || value == null) return;
    final last = value;
    setState(() {
      if (draft.phone == null) phone.text = last.phone;
      if (draft.theme == null) theme.text = last.theme;
      if (draft.people == null && last.joinerNum.trim().isNotEmpty) {
        people.text = last.joinerNum;
      }
      if (draft.content == null) content.text = last.activityContent;
      if (draft.joiners == null) joiners.text = last.joiners;
      draft.philosophy ??= last.isPhilosophySocialSciences;
      draft.offSchool ??= last.isOffSchoolJoiner;
      _defaultPurpose = last.purposeType;
      _applyDefaultPurpose();
    });
  }

  void _applyDefaultPurpose() {
    final last = _defaultPurpose;
    if (!_purposeChosen && last != null && options.any((p) => p.key == last)) {
      draft.purpose = last;
    }
  }

  void _refreshErrors() => setState(() {});

  void _invalidate() {
    if (draft.generation == generation) return;
    // 清除或换路线后不允许旧表单留在新账号上；也关闭本表单的选择弹窗。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) return;
      final navigator = Navigator.of(context);
      navigator.popUntil((r) => identical(r, route));
      navigator.pop();
    });
  }

  Future<void> _loadPurposes(bool force) async {
    final load = widget.data.loadPurposes;
    if (load == null || loading) return;
    setState(() {
      loading = true;
      loadError = null;
    });
    FeatureResult result;
    try {
      result = await load(force);
    } on Object {
      result = const FeatureResult.failure(
        UiError(
          code: UbaaErrorCode.networkError,
          title: '活动类型读取失败',
          message: '请稍后重试',
        ),
      );
    }
    if (!mounted || generation != draft.generation) return;
    setState(() {
      loading = false;
      loadError = result.error;
      if (result.error != null &&
          result.details.isEmpty &&
          options.isNotEmpty) {
        return;
      }
      purposeRoute = result.resolvedRoute;
      final candidates = result.details
          .map((d) => d.presentation)
          .whereType<CgyyPurposePresentation>()
          .toList();
      options = candidates
          .where(
            (p) =>
                p.key > 0 &&
                candidates.where((other) => other.key == p.key).length == 1,
          )
          .toList();
      if (!options.any((p) => p.key == draft.purpose)) {
        draft.purpose = options.isEmpty ? null : options.first.key;
      }
      _applyDefaultPurpose();
    });
  }

  @override
  void dispose() {
    draft.removeListener(_invalidate);
    for (final c in [phone, theme, people, content, joiners]) {
      c.dispose();
    }
    super.dispose();
  }

  void _setPurpose(int value) => setState(() {
    draft.purpose = value;
    _purposeChosen = true;
  });

  Future<void> _continue() async {
    if (_submitting || generation != draft.generation) return;
    final parsedPurpose = draft.purpose;
    final phoneValue = phone.text.trim();
    final themeValue = theme.text.trim();
    final peopleValue = people.text.trim();
    final contentValue = content.text.trim();
    final joinersValue = joiners.text.trim();
    final count = int.tryParse(peopleValue);
    if (selected.isEmpty ||
        phoneValue.isEmpty ||
        themeValue.isEmpty ||
        contentValue.isEmpty ||
        joinersValue.isEmpty ||
        parsedPurpose == null ||
        parsedPurpose <= 0 ||
        count == null ||
        count <= 0) {
      setState(() {
        _submitted = true;
        error = selected.isEmpty ? '请选择预约时段' : '请补全标红的信息';
      });
      return;
    }
    if (widget.data.saveDefaults case final save?) {
      unawaited(
        save(
          CgyyReservationDefaults(
            phone: phoneValue,
            theme: themeValue,
            purposeType: parsedPurpose,
            joinerNum: peopleValue,
            activityContent: contentValue,
            joiners: joinersValue,
            isPhilosophySocialSciences: draft.philosophy ?? false,
            isOffSchoolJoiner: draft.offSchool ?? false,
          ),
        ).catchError((Object _) {}),
      );
    }
    final actions = selected.map((k) => actionsByKey[k]!).toList()
      ..sort((a, b) => a.timeOrdinal.compareTo(b.timeOrdinal));
    final input = CgyySubmitInput(
      actions: actions,
      phone: phoneValue,
      theme: themeValue,
      purposeType: parsedPurpose,
      joinerNum: count,
      activityContent: contentValue,
      joiners: joinersValue,
      isPhilosophySocialSciences: draft.philosophy ?? false,
      isOffSchoolJoiner: draft.offSchool ?? false,
    );
    final submit = widget.data.submit;
    if (submit == null) {
      Navigator.of(context).pop(input);
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _submitting = true;
      error = null;
    });
    try {
      await submit(input);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
    if (mounted && generation == draft.generation) {
      Navigator.of(context).pop(input);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_submitting,
      child: UiFormScaffold(
        title: '填写预约信息',
        canClose: !_submitting,
        error: error,
        secondary: OutlinedButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('返回修改时段'),
        ),
        primary: FilledButton(
          onPressed: _submitting ? null : _continue,
          child: _submitting
              ? const Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    LoadingGlyph(dimension: 16),
                    SizedBox(width: 8),
                    Text('正在提交…'),
                  ],
                )
              : const Text('提交预约'),
        ),
        children: [
          _section('已选时段', [
            Text(
              (widget.selectionLabel ??
                      [
                        widget.target.reservationDate.trim(),
                        ?widget.actionLabels[uiCgyyActionKey(widget.target)],
                      ].join('\n'))
                  .replaceAll('\n', ' · '),
            ),
            if (widget.initialSelection == null && actionsByKey.length > 1)
              Text('选择预约时段（已选 ${selected.length} 个）'),
            if (widget.initialSelection == null && actionsByKey.length > 1)
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final (index, entry) in actionsByKey.entries.indexed)
                    FilterChip(
                      label: Text(
                        widget.actionLabels[entry.key] ?? '时段 ${index + 1}',
                      ),
                      selected: selected.contains(entry.key),
                      onSelected: _submitting
                          ? null
                          : (value) => setState(() {
                              if (!value) {
                                selected.remove(entry.key);
                              } else {
                                uiSelectCgyyAction(
                                  selected,
                                  actionsByKey,
                                  entry.key,
                                );
                              }
                            }),
                    ),
                ],
              ),
          ]),
          _information(),
          _section('附加选项', [
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: draft.philosophy ?? false,
              title: const Text('哲学社会科学类活动'),
              onChanged: _submitting
                  ? null
                  : (v) => setState(() => draft.philosophy = v ?? false),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: draft.offSchool ?? false,
              title: const Text('含校外参与人'),
              onChanged: _submitting
                  ? null
                  : (v) => setState(() => draft.offSchool = v ?? false),
            ),
          ]),
        ],
      ),
    );
  }

  Widget _section(String title, List<Widget> children) =>
      UiFormSection(title: title, children: children);
}

void uiSelectCgyyAction(
  Set<String> selectedKeys,
  Map<String, CgyyReserveAction> actionsByKey,
  String nextKey,
) {
  final next = actionsByKey[nextKey]!;
  final current = selectedKeys
      .map((key) => actionsByKey[key]!)
      .toList(growable: false);
  if (next.canAppendTo(current, hangzhou: false)) {
    selectedKeys.add(nextKey);
    return;
  }
  selectedKeys
    ..clear()
    ..add(nextKey);
}

/// 杭州空间预约按官网规则选择：同一房间可多选、不要求相邻；换房间时重新开始。
/// 单次最多 48 个时段。
void uiSelectHangzhouCgyyAction(
  Set<String> selectedKeys,
  Map<String, CgyyReserveAction> actionsByKey,
  String nextKey,
) {
  final next = actionsByKey[nextKey]!;
  final current = [for (final key in selectedKeys) actionsByKey[key]!];
  if (!next.canAppendTo(current, hangzhou: true)) {
    if (current.every(next.sameReservationTarget)) return;
    selectedKeys.clear();
  }
  selectedKeys.add(nextKey);
}

String uiCgyyActionKey(CgyyReserveAction action) =>
    '${action.venueSiteId}:${action.reservationDate.trim()}:${action.spaceId}:'
    '${action.venueSpaceGroupId ?? ''}:${action.timeId}:${action.timeOrdinal}';
