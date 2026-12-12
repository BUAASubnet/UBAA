part of 'assistant.dart';

Stream<RecordingStudyReply> _askRecording(
  AccountAssistant owner,
  RecordingStudyRequest request,
  AiModelProfile profile,
) {
  final revision = owner._revision;
  BridgeAiTurn? turn;
  late final StreamController<RecordingStudyReply> output;
  Future<void> start() async {
    try {
      owner._check(revision);
      final active = await owner._begin(expectedProfile: profile);
      turn = active.turn;
      if (!output.hasListener) return;
      final result = await active.turn.askRecording(
        request: toRecordingRequest(request),
      );
      await owner._validateOwner(revision);
      if (!output.hasListener) return;
      output.add(fromRecordingReply(result));
    } on Object catch (e) {
      if (output.hasListener) output.addError(_safe(e));
    } finally {
      owner._release(turn);
      turn = null;
      await output.close();
    }
  }

  output = StreamController(onListen: start, onCancel: () => turn?.cancel());
  return output.stream;
}
