part of 'assistant.dart';

/// 订阅持有一轮任务，停止生成时同时取消尚未交付的交互。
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
  final AiTurnTools tools;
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
      tools.onEvent?.call(AiActivity.assistant, phase);
    }
  }

  void cancel() {
    lifecycle(AiPhase.cancelled);
    task?.cancel();
    turn?.cancel();
  }

  Future<void> start() async {
    BridgeAiConversation? saved;
    try {
      owner._check(revision);
      number = ++owner._chatNumber;
      owner._tasks.task?.cancel();
      lifecycle(AiPhase.started);
      owner._checkChatInput(prompt, tools.notice);
      final active = await owner._begin(
        expectedProfile: profile,
        input: prompt,
      );
      turn = active.turn;
      if (!current) return;
      final agenda = tools.agenda;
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
      final run = AssistantTask(
        owner._tasks,
        active,
        profile,
        tools,
        output,
        prompt,
        id,
      );
      task = owner._tasks.task = run;
      // 主动同号换代时，任务释放原句柄和接任句柄。
      owner._turns.remove(active.turn);
      turn = null;
      await run.start(page);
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
