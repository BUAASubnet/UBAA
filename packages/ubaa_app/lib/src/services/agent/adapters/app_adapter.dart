import 'dart:async';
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

Future<AgentActionForm> prepareInteractiveAction(
  String key,
  String title,
  Future<BridgeWriteOutcomeKind> Function(Future<bool> Function(String)) start,
) async {
  final ready = Completer<String?>();
  final decision = Completer<bool>();
  final result =
      start((effect) {
            if (ready.isCompleted) return Future.value(false);
            ready.complete(effect);
            return decision.future;
          })
          .onError((Object error, StackTrace trace) {
            if (!ready.isCompleted) {
              ready.completeError(error, trace);
            } else if (error is! UiError && error is! Exception) {
              Error.throwWithStackTrace(error, trace);
            }
            return _State.unknown;
          })
          .whenComplete(() {
            if (!ready.isCompleted) ready.complete(null);
          });
  final effect = await ready.future ?? _changed();
  return AgentActionForm(
    key,
    'local',
    title,
    effect,
    () {
      decision.complete(true);
      return result;
    },
    dispose: () {
      if (!decision.isCompleted) decision.complete(false);
    },
  );
}

AiGuideCommand _command(BridgeAppRequest request) {
  final options = AiGuideCommand.values.asNameMap();
  if (request.action == _Action.openPage) {
    final page = options[request.page];
    if (page == null ||
        page.kind != AiGuideKind.open ||
        page == AiGuideCommand.ihome) {
      _changed();
    }
    return page;
  }
  if (request.action == _Action.updateSetting) {
    const allowed = {
      'theme': {'light', 'dark', 'systemTheme'},
      'color': {'blue', 'indigo', 'teal', 'purple', 'rose', 'graphite'},
      'campus': {'autoCampus', 'beijing', 'hangzhou'},
      'reminder': {'enableReminder', 'disableReminder'},
      'telemetry': {'disableTelemetry'},
      'maintenance': {'resetRoute', 'resetRecent', 'resetBoya', 'clearCache'},
    };
    if (allowed[request.setting]?.contains(request.value) != true) _changed();
    return options[request.value]!;
  }
  if (request.action == _Action.exportIcs) {
    return AiGuideCommand.exportAgenda;
  }
  if (request.action == _Action.openLiveOrReplay) {
    return switch (request.value) {
      'live' => AiGuideCommand.live,
      'replay' => AiGuideCommand.replay,
      _ => _changed(),
    };
  }
  _changed();
}

Future<AgentActionForm> prepareAppAction(
  BridgeAppRequest request,
  Future<bool> Function() valid,
  AiGuideRun? guide,
) {
  final command = _command(request);
  final run = guide ?? _changed();
  return prepareInteractiveAction(command.name, command.label, (confirm) async {
    final result = await run(
      AiGuidePlan(
        command: command,
        course: request.name,
        session: request.session,
        from: request.from,
        through: request.through,
        includeCompleted: request.includeCompleted,
        confirm: confirm,
      ),
      valid,
    );
    if (result == null || result.unknown) return _State.unknown;
    return switch (result.status) {
      AiTaskLocalStatus.applied || AiTaskLocalStatus.handoff => _State.verified,
      AiTaskLocalStatus.cancelled ||
      AiTaskLocalStatus.declined ||
      AiTaskLocalStatus.skipped ||
      AiTaskLocalStatus.failed => _State.rejected,
      AiTaskLocalStatus.shown ||
      AiTaskLocalStatus.partial ||
      AiTaskLocalStatus.unknown ||
      null => _State.unknown,
    };
  });
}
