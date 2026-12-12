part of 'assistant.dart';

Stream<T> _recordingTurn<T>(
  AccountAssistant owner,
  AiModelProfile profile,
  Future<T> Function(BridgeAiTurn) run, {
  String? input,
}) {
  final revision = owner._revision;
  BridgeAiTurn? turn;
  late final StreamController<T> output;
  Future<void> start() async {
    try {
      owner._check(revision);
      final active = await owner._begin(expectedProfile: profile, input: input);
      turn = active.turn;
      if (!output.hasListener) return;
      final result = await run(active.turn);
      await owner._validateOwner(revision);
      if (!output.hasListener) return;
      output.add(result);
    } on Object catch (e) {
      if (output.hasListener) output.addError(assistantFailure(e));
    } finally {
      owner._release(turn);
      turn = null;
      await output.close();
    }
  }

  output = StreamController(onListen: start, onCancel: () => turn?.cancel());
  return output.stream;
}
