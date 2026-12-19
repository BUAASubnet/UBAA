import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

typedef _Action = BridgeAppAction;
typedef _State = BridgeWriteOutcomeKind;

Never _changed() => throw const FormatException('宿主不支持指定操作');

final class AgentActionForm {
  BridgeAcademicRequest? signin;
  int? exerciseRecordId;
  BridgeMoveReceipt? moved;
  AgentActionForm(
    this.key,
    this.route,
    this.title,
    this.effect,
    this.submit, {
    this.dispose,
    this.exercise,
  });
  final BridgeExerciseRequest? exercise;
  final void Function()? dispose;
  final String key, route, title, effect;
  final Future<BridgeWriteOutcomeKind> Function() submit;
}

Future<AgentActionForm> prepareAppAction(
  BridgeAppRequest request,
  Future<bool> Function() valid,
  AssistantHostActions? actions,
) async {
  final host = actions ?? _changed();
  final (title, prepared) = switch (request.action) {
    _Action.openPage => ('打开页面', host.openPage(request.page ?? _changed())),
    _Action.updateSetting => (
      '修改设置',
      host.updateSetting(
        request.setting ?? _changed(),
        request.value ?? _changed(),
      ),
    ),
    _Action.exportIcs => (
      '导出日历',
      host.exportIcs(request.from, request.through, request.includeCompleted),
    ),
    _Action.openLiveOrReplay => (
      '打开课堂',
      host.openLiveOrReplay(
        request.name ?? _changed(),
        request.session,
        replay: switch (request.value) {
          'live' => false,
          'replay' => true,
          _ => _changed(),
        },
      ),
    ),
  };
  final action = await prepared ?? _changed();
  return AgentActionForm(
    request.page ?? request.value ?? request.action.name,
    'local',
    title,
    action.impact,
    () async {
      if (!await valid()) return _State.rejected;
      return await action.run() == null ? _State.unknown : _State.verified;
    },
  );
}
