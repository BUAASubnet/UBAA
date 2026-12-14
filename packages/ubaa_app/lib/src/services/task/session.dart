import 'dart:async';
import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../bridge/agenda/live_agenda_backend.dart';
import '../../bridge/agenda/models.dart';
import '../../bridge/live_bridge_adapter.dart' show LiveBridgeSessionClient;
import '../../store/resource_store.dart';
import '../assistant_business.dart';
import '../assistant_campus.dart';
import '../assistant_failure.dart';
import '../assistant_memories.dart';
import '../assistant_probe.dart';
import '../assistant_profiles.dart';
import '../assistant_records.dart';
import '../business/files.dart' show isFileBusinessOperation;
import '../records/intent.dart';
import '../task_business.dart';
import 'projection.dart';
import 'planning.dart';
import 'personal.dart';

part 'access.dart';
part 'interaction.dart';
part 'history.dart';
part 'local.dart';

/// 只把当前账号的原业务服务和本机资源交给任务。
final class AssistantTasks {
  AssistantTasks(
    this.service,
    this.connection,
    this.campus,
    this.business,
    this.resources,
    this.records,
    this.window,
  );
  final AssistantRecords? records;
  final RecordWindow window;
  final AiService service;
  final AssistantConnections connection;
  final AssistantCampus? campus;
  final AssistantBusiness? business;
  final ResourceStore? resources;
  final _historyReads = <BridgeAiTurn>{};
  AssistantTask? task;
  int get revision => connection.revision();

  bool hasSession(int? generation) {
    final store = resources;
    return store == null
        ? generation == null
        : !store.isDisposed &&
              store.sessionGeneration == generation &&
              (business == null ||
                  identical(store.activeBridgeClient, business!.client));
  }

  void cancel() {
    task?.cancel();
    for (final turn in _historyReads) {
      turn.cancel();
    }
  }
}

/// 一份聊天订阅依次消费 Rust 的流段。这里只持有当前交接和取消信号。
final class AssistantTask {
  AssistantTask(
    this.owner,
    this.active,
    this.profile,
    this.tools,
    this.output,
    this.prompt,
    this.conversationId,
  ) : sessionGeneration = owner.resources?.sessionGeneration,
      initialProfile = profile,
      revision = owner.revision;
  AssistantTasks owner;
  ActiveAssistantTurn active;
  int revision;
  final int? sessionGeneration;
  final AiModelProfile initialProfile;
  AiModelProfile profile;
  final AiTurnTools tools;
  final String prompt;
  final String? conversationId;
  RecordTurn? _records;
  AiBusinessInteraction? _form;
  AiCampus? _classroomCampus;
  final StreamController<String> output;
  TaskBusiness? business;
  final _stopped = Completer<void>();
  BridgeTaskNeed? _waiting;
  BridgeTaskTicket? _last;
  AiTaskAuthentication? _authentication;
  Completer<BridgeTaskReply?>? _answer;
  BridgeAiTurn? _previous;

  bool get canReport => !_stopped.isCompleted && identical(owner.task, this);
  bool get current =>
      canReport && revision == owner.revision && output.hasListener;
  bool waitingFor(AiTaskAuthentication request) =>
      current &&
      identical(_authentication, request) &&
      _answer?.isCompleted == false;

  void cancel() {
    if (_stopped.isCompleted) return;
    _stopped.complete();
    _records?.clearRefs();
    if (_answer case final answer? when !answer.isCompleted) {
      answer.complete(null);
    }
    business?.dismiss();
    _form?.dismiss?.call();
    active.turn.cancel();
  }

  /// 等待态收到用户新消息：作废当前票据与确认卡并保存脱敏上下文摘要。
  bool supersede() {
    if (_stopped.isCompleted) return false;
    _stopped.complete();
    _records?.clearRefs();
    if (_answer case final answer? when !answer.isCompleted) {
      answer.complete(null);
    }
    business?.dismiss();
    _form?.dismiss?.call();
    return active.turn.supersedeTask();
  }

  void dispose() {
    tools.control?.clear();
    if (identical(owner.task, this)) owner.task = null;
    business?.dismiss();
    _previous?.dispose();
    active.turn.dispose();
  }

  void emit(AiTaskEvent event) {
    if (current) tools.onTask(event);
  }

  Future<void> start(BridgeAiConversation page) async {
    tools.control?.bind(supersede);
    await owner._bindCalendar(active, selected: tools.campus);
    final access = await _access();
    _records = owner.window.begin((
      access.account,
      active.binding.generation,
      profile.id,
      profile.baseUrl,
      profile.model,
      conversationId,
      tools.agenda?.session,
    ), calendarAccess: profile.allows(AiDataCategory.calendar));
    final selection = tools.agenda?.selection;
    if (selection != null &&
        (selection.numbers.isEmpty ||
            selection.numbers.any((n) => n < 1 || n > 31))) {
      throw const AiException('请重新选择有效的复习计划。');
    }
    var stream = active.turn.startTask(
      entry: tools.notice == null && selection == null
          ? null
          : BridgeTaskEntry(
              notice: tools.notice != null,
              selection: selection == null
                  ? null
                  : BridgeAiStudySelection(
                      cardId: selection.cardId,
                      numbers: Uint8List.fromList(selection.numbers),
                    ),
            ),
      conversation: page,
      prompt: prompt,
      readOnly: tools.readOnly,
      access: access,
    );
    while (current) {
      final need = await _segment(stream);
      _previous?.dispose();
      _previous = null;
      if (need == null || !current) return;
      final ticket = need.ticket;
      final before = owner;
      var reply = await _respond(need);
      if (!current) return;
      if (reply == null) {
        await _allowAlways(need);
        reply = const BridgeTaskReply(
          kind: BridgeTaskReplyKind.permissionSaved,
          reads: [],
        );
      }
      if (identical(before, owner)) {
        final checked = await _access(need);
        _waiting = null;
        stream = active.turn.resumeTask(
          ticket: ticket,
          reply: reply,
          access: checked,
        );
      } else {
        stream = await _handoff(need);
      }
    }
  }

  Future<BridgeTaskNeed?> _segment(Stream<BridgeTaskEvent> stream) async {
    await for (final event in stream) {
      if (!current) return null;
      if (event.kind != BridgeTaskEventKind.need) await _access();
      switch (event.kind) {
        case BridgeTaskEventKind.progress:
          emit(AiTaskProgress(AiTaskPhase.values.byName(event.phase.name)));
        case BridgeTaskEventKind.card:
          emit(projectTaskDelivery(event.delivery!));
        case BridgeTaskEventKind.receipt:
          emit(projectTaskReceipt(event.receipt!));
        case BridgeTaskEventKind.usage:
          final usage = event.usage!;
          emit(
            AiTaskUsage(
              requests: usage.requests,
              tools: usage.tools,
              inputTokens: usage.inputTokens?.toInt(),
              outputTokens: usage.outputTokens?.toInt(),
            ),
          );
        case BridgeTaskEventKind.need:
          final need = event.need!;
          final last = _last;
          if (last != null &&
              (last.task != need.ticket.task ||
                  need.ticket.serial <= last.serial)) {
            throw const AiException('任务步骤已失效，请先核对已有结果。');
          }
          _last = need.ticket;
          _waiting = need;
          await _access(need);
          emit(AiTaskProgress(AiTaskPhase.values.byName(event.phase.name)));
          return need;
        case BridgeTaskEventKind.finished:
          if (event.finished!.message case final text?) output.add(text);
          emit(projectTaskFinished(event.finished!));
          return null;
      }
    }
    if (current) throw const AiException('任务已中断，请先核对已有结果。');
    return null;
  }

  /// 在旧账号服务销毁前接走当前等待。普通登录不持有这张认证卡。
  void authenticated(AiTaskAuthentication request, AssistantTasks next) {
    if (!waitingFor(request)) return;
    if (owner.connection.store.accountId != next.connection.store.accountId ||
        !identical(owner.resources, next.resources) ||
        !next.hasSession(sessionGeneration)) {
      cancel();
      return;
    }
    if (!identical(owner, next)) {
      business?.dismiss();
      business = null;
      owner.task = null;
      owner = next;
      owner.task = this;
      revision = next.revision;
    }
    _answer!.complete(
      const BridgeTaskReply(
        kind: BridgeTaskReplyKind.authenticated,
        accepted: true,
        reads: [],
      ),
    );
  }

  Future<Stream<BridgeTaskEvent>> _handoff(BridgeTaskNeed need) async {
    _records = null;
    final prior = active;
    final fresh = await owner.connection.begin(
      expectedProfile: profile,
      usesKey: prior.usesKey,
    );
    _previous = prior.turn;
    active = fresh;
    if (fresh.binding.account.id != prior.binding.account.id ||
        fresh.binding.generation <= prior.binding.generation) {
      throw const AiException('账号未完成原地重认证，请重新登录。');
    }
    await owner._bindCalendar(active, selected: tools.campus);
    final checked = await _access(need);
    _waiting = null;
    return fresh.turn.handoffTask(
      previous: prior.turn,
      ticket: need.ticket,
      access: checked,
    );
  }
}
