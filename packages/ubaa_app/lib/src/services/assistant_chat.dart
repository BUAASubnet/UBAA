part of 'assistant.dart';

BridgeTaskEntry _entry(AiTurnTools? tools) {
  if (tools?.business != null) return BridgeTaskEntry.single;
  if (tools?.notice != null) return BridgeTaskEntry.notice;
  if (tools?.record != null ||
      tools?.recall != null ||
      tools?.agenda?.selection != null ||
      tools?.campusQuery == true) {
    return BridgeTaskEntry.legacy;
  }
  return tools?.readOnly == true
      ? BridgeTaskEntry.readOnly
      : BridgeTaskEntry.chat;
}

/// 文字流的订阅拥有这一轮；选择入口后不再尝试另一条执行路径。
final class _AssistantChat {
  _AssistantChat(
    this.owner,
    this.prompt,
    this.profile,
    this.id,
    this.authorizedRevision,
    this.tools,
  ) : revision = owner._revision;
  final AccountAssistant owner;
  final int revision;
  final String prompt;
  final AiModelProfile profile;
  final String? id;
  final int? authorizedRevision;
  final AiTurnTools? tools;
  late final output = StreamController<String>(
    onListen: start,
    onCancel: cancel,
  );
  BridgeAiTurn? turn;
  AssistantTask? task;
  bool ended = false;
  late int number;

  bool get current =>
      !owner._closed &&
      revision == owner._revision &&
      number == owner._chatNumber &&
      output.hasListener;

  void lifecycle(AiPhase phase) {
    if (ended) return;
    ended = phase != AiPhase.started;
    if (!owner._closed && revision == owner._revision) {
      tools?.onEvent?.call(AiActivity.assistant, phase);
    }
  }

  void cancel() {
    lifecycle(AiPhase.cancelled);
    task?.cancel();
    owner._businessDialogs.remove(turn)?.dismiss?.call();
    turn?.cancel();
  }

  Future<void> start() async {
    BridgeAiConversation? saved;
    try {
      owner._check(revision);
      number = ++owner._chatNumber;
      owner._tasks.task?.cancel();
      lifecycle(AiPhase.started);
      owner._checkChatInput(prompt, tools?.notice);
      final single = businessRequest(tools, prompt, id, authorizedRevision);
      final active = await owner._begin(
        expectedProfile: profile,
        input: prompt,
      );
      turn = active.turn;
      if (!current) return;
      final route = await active.turn.routeTask(
        prompt: prompt,
        entry: _entry(tools),
      );
      if (!current) return;
      if (route != BridgeTaskRoute.legacy ||
          single != null ||
          tools == null ||
          tools?.recall != null) {
        owner._recordWindow.clear();
      }
      if (route == BridgeTaskRoute.unsupported) {
        throw const AiException('暂不支持这组操作，请分开查询或到原业务页办理。');
      }
      if (single != null) {
        if (route != BridgeTaskRoute.legacy) {
          throw const AiException('请单独发起一笔业务');
        }
        final result = await owner._runBusiness(
          single,
          active.turn,
          prompt,
          profile,
          () => current,
          tools,
        );
        if (current) output.add(result);
        return;
      }
      if (route == BridgeTaskRoute.task && tools?.onTask == null) {
        throw const AiException('请在支持任务卡片的聊天页提问。');
      }
      final agenda = tools?.agenda;
      final page = await owner._chatPage(
        active.service,
        id,
        authorizedRevision,
        agenda?.session,
        revision,
        () => current,
      );
      if (page == null) return;
      if (id != null && agenda == null) saved = page;
      if (!current) return;
      if (route == BridgeTaskRoute.task) {
        final run = AssistantTask(
          owner._tasks,
          active,
          profile,
          tools!,
          output,
        );
        task = owner._tasks.task = run;
        // 任务可跨主动同号换代，由执行器单独释放原句柄和接任句柄。
        owner._turns.remove(active.turn);
        turn = null;
        await run.start(page);
      } else {
        await owner._answer(active, page, prompt, profile, tools, id, output);
      }
    } on Object catch (error) {
      lifecycle(assistantFailurePhase(error));
      if (output.hasListener && (task?.canReport ?? !owner._closed)) {
        output.addError(assistantFailure(error));
      }
      task?.cancel();
    } finally {
      lifecycle(AiPhase.completed);
      saved?.dispose();
      owner._release(turn);
      turn = null;
      task?.dispose();
      task = null;
      await output.close();
    }
  }
}
