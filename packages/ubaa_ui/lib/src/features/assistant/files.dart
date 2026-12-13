import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../app/navigation/shell_inputs.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../bhpan/dialogs.dart';
import '../bhpan/selection.dart' show bhpanRunBatch, BhpanBatchStatus;
import '../bhpan/format.dart';
import '../bhpan/shares_page.dart';
import '../bhpan/share_form.dart';
import '../bhpan/write_flow.dart';
import '../cloud_print/view.dart';
import '../coursework/assignment_access.dart';
import '../spoc_classroom/classroom_format.dart';
import '../spoc_classroom/slide_export_page.dart';

part 'files_course.dart';
part 'files_assignment.dart';
part 'files_batch.dart';
part 'files_drive.dart';
part 'files_print.dart';
part 'files_targets.dart';

/// 只随当前账号的助手入口传入。文件、句柄和回执不进入对话或模型工具。
final class AiFileAccess {
  const AiFileAccess({
    required this.isCurrent,
    this.files = const ShellFileInputs(),
    this.assignments = const AssignmentDetailAccess(),
    this.readAssignments,
    this.write,
  });
  final bool Function() isCurrent;
  final ShellFileInputs files;
  final AssignmentDetailAccess assignments;
  final Future<FeatureResult> Function(String? assignmentId)? readAssignments;
  final Future<ActionResult> Function(BhpanMutation)? write;
}

typedef _Field = AiBusinessField;

typedef _Task = Future<_Receipt> Function();
typedef _Receipt = ({String summary, String detail, AiFileOutcome outcome});
_Receipt _result(
  String summary, [
  String? detail,
  AiFileOutcome outcome = AiFileOutcome.completed,
]) => (summary: summary, detail: detail ?? summary, outcome: outcome);

final class _Cancelled implements Exception {
  const _Cancelled();
}

typedef _Proposal = ({
  AiFileKind kind,
  AiBusinessCriteria? criteria,
  Future<bool> Function() current,
  bool Function() active,
  Completer<_Receipt> result,
});

/// 等待本次本机操作结束，只向办理轮返回不含目标和文件名的结论。
AiBusinessFiles fileHandoff(
  ValueChanged<Widget?> show,
  AiFileAccess access,
  AiService service,
  AiModelProfile profile,
  ValueListenable<int> scope,
  bool Function() active,
) => (kind, current, {criteria}) async {
  if (!active() || !access.isCurrent()) {
    return (summary: _changed.message, outcome: AiFileOutcome.skipped);
  }
  final result = Completer<_Receipt>();
  show(
    AiFilesPage._proposed(
      key: ObjectKey(result),
      access: access,
      service: service,
      profile: profile,
      scope: scope,
      proposal: (
        kind: kind,
        criteria: criteria,
        current: current,
        active: active,
        result: result,
      ),
    ),
  );
  final receipt = await result.future;
  if (active()) show(null);
  return (
    summary: criteria?.isBatch == true ? receipt.detail : receipt.summary,
    outcome: receipt.outcome,
  );
};

class AiFilesPage extends StatefulWidget {
  const AiFilesPage({
    required this.access,
    required this.service,
    required this.profile,
    required this.scope,
    super.key,
  }) : _proposal = null;
  const AiFilesPage._proposed({
    required this.access,
    required this.service,
    required this.profile,
    required this.scope,
    required _Proposal proposal,
    required super.key,
  }) : _proposal = proposal;
  final _Proposal? _proposal;
  final AiFileAccess access;
  final AiService service;
  final AiModelProfile profile;
  final ValueListenable<int> scope;

  @override
  State<AiFilesPage> createState() => _FilesState();
}

const _unknown = '结果未知，请先到对应业务页面核对，不要重复提交。';
final _cancelled = _result('已取消', null, AiFileOutcome.cancelled);
final _uncertainReceipt = _result(_unknown, null, AiFileOutcome.unknown);
const _changed = AiException('账号、服务或权限已变化，请返回助手重新选择。');

class _FilesState extends State<AiFilesPage> {
  late final _generation = widget.scope.value;
  AiFileAccess get _access => widget.access;
  ShellFileInputs get _files => _access.files;
  AssignmentDetailAccess get _assignments => _access.assignments;
  String? _operation, _receipt;
  bool _dispatched = false, _manualTarget = false;
  Widget? _approval;
  Completer<bool>? _answer;
  AiBusinessCriteria? get _criteria => widget._proposal?.criteria;
  bool get _autonomous => _criteria != null && widget.profile.fullAccess;
  final _rechecks = <Future<void> Function()>[];
  ConnectionMode? _routeUsed;
  void _bindRoute(ConnectionMode route) {
    if ((_routeUsed ??= route) != route)
      throw const AiException('连接路线已变化，未提交。');
  }

  BhpanTransferTask? _transfer;
  ModalRoute<dynamic>? _route;

  @override
  void initState() {
    super.initState();
    final proposal = widget._proposal;
    if (proposal == null) return;
    widget.scope.addListener(_scopeChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_current() || _route?.isCurrent != true) return;
      final kind = proposal.kind;
      final task = _tasks[kind];
      if (task == null) {
        proposal.result.complete(
          _result('当前设备不支持${kind.label}，未执行。', null, AiFileOutcome.skipped),
        );
        return;
      }
      _run(kind.label, task);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    widget.scope.removeListener(_scopeChanged);
    _scopeChanged();
    super.dispose();
  }

  void _scopeChanged() {
    _transfer?.cancel();
    final waiting = _answer;
    if (waiting != null && !waiting.isCompleted) waiting.complete(false);
    final result = widget._proposal?.result;
    if (result != null && !result.isCompleted)
      result.complete(_dispatched ? _uncertainReceipt : _cancelled);
  }

  bool _current() =>
      mounted &&
      _route?.isActive == true &&
      widget.scope.value == _generation &&
      (widget._proposal?.active() ?? true) &&
      _access.isCurrent();

  Future<void> _check() async {
    if (!_current()) throw _changed;
    if (widget._proposal case final proposal?) {
      if (!await proposal.current() || !_current()) throw _changed;
      return;
    }
    final expected = widget.profile;
    final actual = (await widget.service.profiles()).firstOrNull;
    if (!_current() ||
        actual == null ||
        actual.id != expected.id ||
        actual.name != expected.name ||
        actual.model != expected.model ||
        actual.baseUrl != expected.baseUrl ||
        actual.campusAccess != expected.campusAccess ||
        actual.fullAccess != expected.fullAccess) {
      throw _changed;
    }
  }

  Future<T> _required<T extends Object>(Future<T?> result) async {
    final value = await result;
    if (value == null) throw const _Cancelled();
    await _check();
    return value;
  }

  // 上轮只提供身份，服务本轮返回的对象才可以交给文件操作。
  bool _sameReference(Object item, AiFileReference ref) => switch (item) {
    SpocCourse() => item.courseId == ref.parent,
    SpocCourseFile() =>
      !item.isFolder && item.id == ref.id && item.name == ref.title,
    ClassroomSessionSummary() =>
      item.subId == ref.id && item.title == ref.title,
    (String title, SpocAssignmentPresentation value) =>
      value.courseId == ref.parent &&
          value.assignmentId == ref.id &&
          title == ref.title,
    BhpanItem() => item.handle == ref.id && item.name == ref.title,
    BhpanShare() => item.handle == ref.id && item.title == ref.title,
    PrintDocumentEntry() =>
      !item.merged && item.id == ref.id && item.name == ref.title,
    _ => false,
  };

  Future<T> _choose<T extends Object>(
    String title,
    Iterable<T> choices,
    String Function(T) label, {
    String? Function(T)? detail,
    String? submit,
    AiBusinessFacts Function(T)? facts,
    bool requireSelection = false,
  }) async {
    await _check();
    if (_criteria case final filter?) {
      final reference = filter.reference;
      if (reference != null) {
        choices = choices
            .where((item) => _sameReference(item, reference))
            .toList();
        if (choices.length != 1)
          throw const AiException('原条目已变化或不唯一，请重新查询，未执行。');
      }
      String titleOf(T item) => [label(item), ?detail?.call(item)].join(' · ');
      choices = choices.where((item) {
        final values = facts?.call(item) ?? {_Field.name: label(item)};
        return filter.matches(
          values,
          partial: !values.containsKey(_Field.name),
        );
      }).toList();
      if (choices.isEmpty)
        throw const AiException('没有完全符合条件的项目，请核对完整名称、编号和所在位置。');
      if ((!requireSelection || reference != null) && choices.length == 1)
        return choices.single;
      if (choices.map(titleOf).toSet().length != choices.length) {
        throw const AiException('无法区分同名项目，请在对应业务页面核对。');
      }
      _manualTarget = true;
      submit = null;
    }
    if (choices.isEmpty) throw const AiException('当前没有可选的项目。');
    if (!mounted) throw _changed;
    void select(BuildContext c, T choice) {
      if (ModalRoute.isCurrentOf(c) == true) Navigator.pop(c, choice);
    }

    return _required(
      showDialog<T>(
        context: context,
        builder: (c) => UiScopeBoundary(
          generation: widget.scope,
          child: SimpleDialog(
            title: Text(title),
            children: [
              for (final choice in choices)
                ListTile(
                  title: Text(label(choice)),
                  subtitle: switch (detail?.call(choice)) {
                    final value? when value.isNotEmpty => Text(value),
                    _ => null,
                  },
                  onTap: submit == null ? () => select(c, choice) : null,
                  trailing: submit == null
                      ? null
                      : FilledButton.tonal(
                          onPressed: () => select(c, choice),
                          child: Text(submit),
                        ),
                ),
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('取消'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirm(String title, String message, String action) async {
    await _check();
    if (!mounted) throw _changed;
    final accepted = widget._proposal != null
        ? await _approve(title, message, action)
        : await uiConfirmIrreversible(
            context,
            title: title,
            message: message,
            action: action,
            danger: true,
            generation: widget.scope,
          );
    if (!accepted) throw const _Cancelled();
    await _check();
  }

  Future<bool> _approve(String title, String message, String action) {
    final reply = _answer = Completer<bool>();
    void choose(bool answer) {
      if (reply.isCompleted) return;
      setState(() => _approval = null);
      reply.complete(answer);
    }

    setState(
      () => _approval = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Text(message),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(onPressed: () => choose(true), child: Text(action)),
              TextButton(
                onPressed: () => choose(false),
                child: const Text('取消'),
              ),
            ],
          ),
        ],
      ),
    );
    return reply.future;
  }

  final _sentHandles = <String>{};

  /// 每个已核对的句柄最多派发一次，单项操作不能切换为批量。
  Future<T> _dispatch<T>(
    Future<T> Function() send, {
    String? batchHandle,
  }) async {
    await _check();
    if (_route?.isCurrent != true) throw _changed;
    if (batchHandle == null
        ? _dispatched
        : _criteria?.isBatch != true || !_sentHandles.add(batchHandle))
      throw _changed;
    setState(() => _dispatched = true);
    return send();
  }

  bool _uncertain(UiError? error) =>
      error == null ||
      error.action == UiErrorAction.verify ||
      error.code == UbaaErrorCode.outcomeUnknown ||
      error.code == UbaaErrorCode.networkError ||
      error.code == UbaaErrorCode.timeout;

  _Receipt _failure(UiError? error) {
    if (_dispatched && _uncertain(error)) {
      return _uncertainReceipt;
    }
    return _result(
      '办理未完成。',
      error?.message ?? '未完成，请检查权限和网络。',
      AiFileOutcome.failed,
    );
  }

  Future<void> _run(String title, _Task operation) async {
    if (_operation != null || _route?.isCurrent != true) return;
    _routeUsed = null;
    _rechecks.clear();
    _manualTarget = false;
    setState(() => _operation = title);
    _Receipt result;
    try {
      await _check();
      result = await operation();
    } on _Cancelled {
      result = _cancelled;
    } on AiException catch (error) {
      result = _dispatched
          ? _uncertainReceipt
          : _result(error.message, null, AiFileOutcome.skipped);
    } on Object catch (error) {
      result = _failure(error is UiError ? error : null);
    }
    if (!mounted || _route?.isActive != true) return;
    if (!_current()) {
      result = _dispatched
          ? _uncertainReceipt
          : _result(_changed.message, null, AiFileOutcome.skipped);
    }
    if (widget._proposal case final request?) {
      if (!request.result.isCompleted) request.result.complete(result);
    } else {
      setState(() => _receipt = result.detail);
    }
  }

  Map<AiFileKind, _Task> get _tasks => {
    if (_assignments.files?.service != null &&
        _assignments.files?.downloadCourseFile != null)
      AiFileKind.courseDownload: _courseFile,
    if (_access.readAssignments != null &&
        _assignments.files?.downloadFile != null) ...{
      AiFileKind.spocAttachmentDownload: () =>
          _assignmentDownload(submitted: false),
      AiFileKind.spocSubmissionDownload: () =>
          _assignmentDownload(submitted: true),
    },
    if (_assignments.classroom?.exportSlides != null)
      AiFileKind.classroomPptExport: _slides,
    if (_access.readAssignments != null &&
        _assignments.submit != null &&
        _assignments.pickFile != null)
      AiFileKind.spocSubmit: _submit,
    if (_files.cloudPrintService != null) ..._printTasks(),
    if (_files.bhpanService != null) ..._driveTasks(),
  };

  Widget _menu() {
    final tasks = _tasks;
    final groups = <String, List<AiFileKind>>{};
    for (final kind in tasks.keys) {
      (groups[_category(kind)] ??= []).add(kind);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('${widget.profile.name} · 请选择要办理的操作。文件和选择只在本机使用。'),
        if (widget.profile.fullAccess)
          const Text('全部权限：对话中明确委托的低影响操作可直接办理。提交作业、永久删除和批量操作仍需确认。'),
        for (final group in groups.entries)
          ExpansionTile(
            key: PageStorageKey(group.key),
            title: Text(group.key),
            initiallyExpanded: groups.length == 1,
            children: [
              for (final kind in group.value)
                ListTile(
                  title: Text(kind.label),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _run(kind.label, tasks[kind]!),
                ),
            ],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget._proposal != null) {
      return SingleChildScrollView(
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child:
                _approval ??
                Text(
                  _dispatched
                      ? '正在办理，请等待回执…'
                      : '正在核对${widget._proposal!.kind.label}…',
                ),
          ),
        ),
      );
    }
    return PopScope(
      canPop: !_dispatched || _receipt != null,
      child: Scaffold(
        appBar: AppBar(title: Text(_operation ?? '文件办理')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: _operation == null
                  ? SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: _menu(),
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_receipt case final receipt?) ...[
                            Text(receipt),
                            const SizedBox(height: 20),
                            FilledButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text('返回助手'),
                            ),
                          ] else ...[
                            TickerMode(
                              enabled: ModalRoute.isCurrentOf(context) == true,
                              child: const LinearProgressIndicator(),
                            ),
                            const SizedBox(height: 16),
                            Text(_dispatched ? '正在办理，请等待回执…' : '正在读取或等待选择…'),
                          ],
                        ],
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

String _category(AiFileKind kind) => switch (kind) {
  AiFileKind.courseDownload || AiFileKind.classroomPptExport => '课程与课堂',
  AiFileKind.spocSubmit ||
  AiFileKind.spocAttachmentDownload ||
  AiFileKind.spocSubmissionDownload => '作业',
  AiFileKind.bhpanDownload ||
  AiFileKind.bhpanPreview ||
  AiFileKind.bhpanUpload ||
  AiFileKind.bhpanCreateFolder ||
  AiFileKind.bhpanRename ||
  AiFileKind.bhpanMove ||
  AiFileKind.bhpanCopy ||
  AiFileKind.bhpanRecycle ||
  AiFileKind.bhpanRestore ||
  AiFileKind.bhpanDeleteForever ||
  AiFileKind.bhpanCreateShare ||
  AiFileKind.bhpanUpdateShare ||
  AiFileKind.bhpanCancelShare ||
  AiFileKind.bhpanSaveReceived ||
  AiFileKind.bhpanCopyLink ||
  AiFileKind.bhpanDownloadReceived => '云盘与分享',
  AiFileKind.printUpload ||
  AiFileKind.scanSave ||
  AiFileKind.printPreview ||
  AiFileKind.scanPreview ||
  AiFileKind.printDelete ||
  AiFileKind.scanDelete => '云打印与扫描',
};

Future<void> _release(Future<void> Function()? release) async {
  try {
    await release?.call();
  } on Object {
    // 系统清理失败不能把已完成的写入误报为可重试。
  }
}
