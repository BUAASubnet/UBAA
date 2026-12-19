import 'package:ubaa_app/src/services/assistant_types.dart';
import 'app_adapter.dart';
import 'domain_reader.dart';
import 'dart:io';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../bridge/bridge_adapter.dart';
import '../../../session/app_session_writes.dart';
import '../../../store/resource_keys.dart';
import '../../../store/resource_store.dart';
import '../../assistant_business.dart';

import '../../business/job.dart';
import 'assignments_adapter.dart' show verifiedSpocDetail;
import '../host_resources.dart';
part 'academic_adapter.dart';
part 'exercise_adapter.dart';
part 'files_adapter.dart';

typedef _View = BridgeFilesView;
typedef _State = BridgeWriteOutcomeKind;
typedef _Op = BridgeAiBusiness;
typedef _Valid = Future<bool> Function();
Never _changed() => throw const FormatException('无法核实当前目标或资格');

final class AgentDomainHost {
  AgentDomainHost(
    this.store,
    this.client,
    this.writes,
    this.ui,
    this.hostActions,
    this.account, [
    this.route,
  ]) : owner = account(),
       generation = store.sessionGeneration;
  final String? Function() account;
  final ResourceStore store;
  final BridgeSessionClient client;
  final AppSessionWrites writes;
  AiBusinessInteraction ui;
  AssistantHostActions? hostActions;
  final String? owner;
  final int generation;
  final ConnectionMode? route;
  BusinessJob _job(_Valid valid) => BusinessJob(client, writes, ui, valid);

  Future<BridgeAgentReply> call(
    BridgeAgentHostCall call,
    AgentHostResourceStore resources,
    Future<bool> Function() valid,
  ) async {
    bool current() =>
        owner != null &&
        account() == owner &&
        !store.isDisposed &&
        store.sessionGeneration == generation &&
        identical(store.activeBridgeClient, client);
    Future<bool> active() async => current() && await valid() && current();
    if (!await active()) _changed();
    final request =
        call.academic ??
        call.files ??
        call.exercise ??
        call.app ??
        call.campusInfo ??
        _changed();
    switch (call.kind) {
      case BridgeAgentHostKind.read:
        final reader = DomainReader(store, client, active, owner!);
        final reply = await _read(reader, request, active);
        await reader.check();
        return reply;
      case BridgeAgentHostKind.prepare:
        final form = await _prepare(request, active);
        if (!await active()) {
          form.dispose?.call();
          _changed();
        }
        final token = resources.put((
          form.exercise ?? form.signin ?? request,
          form,
        ), dispose: form.dispose);
        return BridgeAgentReply(
          kind: BridgeAgentReplyKind.prepared,
          actionPrepared: BridgeActionPrepared(
            key: form.key,
            effect: form.effect,
            route: form.route,
            exercise: form.exercise,
            signin: form.signin?.target,
            hostResourceToken: token,
            confirmation: BridgeAgentConfirmation(
              target: form.title,
              consequence: form.effect,
              conflicts: const [],
            ),
          ),
        );
      case BridgeAgentHostKind.submit:
        final pair = resources.take<(Object, AgentActionForm)>(
          call.hostResourceToken ?? '',
        );
        if (pair == null || pair.$1 != request || !await active()) {
          pair?.$2.dispose?.call();
          return _outcome('', _State.rejected);
        }
        final form = pair.$2;
        _State state;
        try {
          state = await form.submit();
        } on UiError {
          state = _State.unknown;
        } on Exception {
          state = _State.unknown;
        }
        if (!await active()) return _outcome('', _State.unknown);
        return _outcome(
          form.key,
          state,
          form: form,
          appAction: request is BridgeAppRequest ? request.action : null,
        );
    }
  }

  Future<BridgeAgentReply> _read(
    DomainReader reader,
    Object request,
    _Valid valid,
  ) async {
    if (request is BridgeAppRequest &&
        (request.action == BridgeAppAction.openPage ||
            request.action == BridgeAppAction.openLiveOrReplay)) {
      final form = await prepareAppAction(request, valid, hostActions);
      return _outcome(
        form.key,
        await form.submit(),
        read: true,
        appAction: request.action,
      );
    }
    if (request is BridgeAcademicRequest) {
      if (request.check == true)
        return _outcome(
          request.target!.key,
          await _check(request, valid),
          read: true,
        );
      return BridgeAgentReply(
        kind: BridgeAgentReplyKind.read,
        academicPage: await reader.academic(request),
      );
    }
    if (request is BridgeCampusInfoRequest)
      return BridgeAgentReply(
        kind: BridgeAgentReplyKind.read,
        campusInfoPage: await reader.campus(
          request,
          route,
          request.scope == BridgeCampusInfoScope.appStatus &&
              writes.offline.value,
        ),
      );
    if (request is BridgeFilesRequest) {
      if (request.detail == true) return _detail(request, valid);
      if (request.check == true)
        return _outcome(
          request.target == null ? '' : fileKey(request.target!),
          await _checkRemoval(request),
          read: true,
        );
      return BridgeAgentReply(
        kind: BridgeAgentReplyKind.read,
        filesPage: await reader.files(request),
      );
    }
    if (request is BridgeExerciseRequest)
      return _outcome(
        _exerciseKey(request),
        await _checkExercise(request, _job(valid)),
        read: true,
      );
    _changed();
  }

  Future<AgentActionForm> _prepare(Object request, _Valid valid) =>
      switch (request) {
        BridgeAcademicRequest() =>
          request.action == BridgeAcademicAction.classroomQrSignin
              ? _scan(request, valid)
              : _academic(request, valid),
        BridgeFilesRequest() => _file(request, valid),
        BridgeExerciseRequest() => _exercise(valid),
        BridgeAppRequest() => prepareAppAction(request, valid, hostActions),
        _ => _changed(),
      };
  BridgeAgentReply _outcome(
    String key,
    _State state, {
    bool read = false,
    AgentActionForm? form,
    BridgeAppAction? appAction,
  }) => BridgeAgentReply(
    kind: read ? BridgeAgentReplyKind.read : BridgeAgentReplyKind.submitted,
    outcome: BridgeWriteOutcome(
      kind: state,
      actionKey:
          state == _State.verified ||
              form?.moved != null ||
              form?.exerciseRecordId != null
          ? key
          : null,
      moved: form?.moved,
      exerciseRecordId: form?.exerciseRecordId,
      appAction: appAction,
    ),
  );
}
