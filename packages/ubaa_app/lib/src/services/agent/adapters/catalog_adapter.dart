import 'app_adapter.dart';
import 'dart:io';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../bridge/bridge_adapter.dart';
import '../../../session/app_session.dart';
import '../../../session/app_session_writes.dart';
import '../../../store/resource_keys.dart';
import '../../../store/resource_store.dart';
import '../../assistant_business.dart';
import '../../assistant_records.dart';
import '../../business/job.dart';
import '../../records/intent.dart';
import '../../records/assignments.dart';
import '../../records/reader.dart';
import '../host_resources.dart';

part 'academic_adapter.dart';
part 'campus_adapter.dart';
part 'files_adapter.dart';

typedef _Action = BridgeCatalogAction;
typedef _Scope = BridgeCatalogScope;
typedef _State = BridgeWriteOutcomeKind;
typedef _Topic = BridgeRecordTopic;
typedef _Op = BridgeAiBusiness;
typedef _Valid = Future<bool> Function();
typedef _Target = ({
  RecordScope source,
  RecordScope? link,
  Map<BridgeAiBusiness, Object> operations,
  AiCardRow row,
});

Never _changed() => throw const FormatException('无法核实当前目标或资格');

final class AgentCatalogAdapter {
  AgentCatalogAdapter(
    this.store,
    this.client,
    this.writes,
    this.ui,
    this.guide,
    this.account,
  ) : owner = account(),
      generation = store.sessionGeneration;
  final String? Function() account;
  final ResourceStore store;
  final BridgeSessionClient client;
  final AppSessionWrites writes;
  final AiBusinessInteraction ui;
  final AiGuideRun? guide;
  final String? owner;
  final int generation;
  final _targets = <String, _Target>{};
  final _keys = <Object, String>{};
  final _exerciseReceipts = <String, (int, int, int)>{};
  final _evaluationIds = <String, String>{};
  final _moves =
      <(String, String, BridgeCatalogAction), (String, String, String)>{};
  int _sequence = 0;

  BusinessJob _job(_Valid valid) => BusinessJob(
    client,
    writes,
    () => null,
    (_) {},
    ui,
    valid,
    criteria: const AiBusinessCriteria(),
    resources: store,
  );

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
    final request = call.catalog!;
    switch (call.kind) {
      case BridgeAgentHostKind.read:
        if (request.check == true) {
          final result = await _check(request, active);
          return _outcome(request.target!, result, read: true);
        }
        if (request.detail == true) return _detail(request, active);
        return BridgeAgentReply(
          kind: BridgeAgentReplyKind.read,
          catalogPage: await _list(request, active),
        );
      case BridgeAgentHostKind.prepare:
        final form = await _prepare(request, active);
        if (!await active()) {
          form.dispose?.call();
          _changed();
        }
        final token = resources.put((request, form), dispose: form.dispose);
        return BridgeAgentReply(
          kind: BridgeAgentReplyKind.prepared,
          catalogPrepared: BridgeCatalogPrepared(
            request: request,
            key: form.key,
            effect: form.effect,
            route: form.route,
            hostResourceToken: token,
            confirmation: BridgeAgentConfirmation(
              target: form.title,
              consequence: form.effect,
              conflicts: const [],
            ),
          ),
        );
      case BridgeAgentHostKind.submit:
        final pair = resources.take<(BridgeCatalogRequest, AgentActionForm)>(
          call.hostResourceToken ?? '',
        );
        if (pair == null ||
            pair.$1 != request ||
            call.submitToken == null ||
            !await active()) {
          pair?.$2.dispose?.call();
          return _outcome('', _State.rejected);
        }
        final state = await pair.$2.submit();
        return _outcome(pair.$2.key, await active() ? state : _State.unknown);
    }
  }

  BridgeAgentReply _outcome(String key, _State state, {bool read = false}) =>
      BridgeAgentReply(
        kind: read ? BridgeAgentReplyKind.read : BridgeAgentReplyKind.submitted,
        outcome: BridgeWriteOutcome(
          kind: state,
          catalogKey: state == _State.verified ? key : null,
        ),
      );

  Future<AgentActionForm> _prepare(
    BridgeCatalogRequest request,
    _Valid valid,
  ) => switch (request.action!) {
    _Action.boyaSelect ||
    _Action.boyaDrop ||
    _Action.boyaSignin ||
    _Action.boyaSignout ||
    _Action.submitEvaluation => _academic(request, valid),
    _Action.classroomQrSignin => _scan(request, valid),
    _Action.exerciseCheckin => _exercise(valid),
    _Action.openPage ||
    _Action.updateSetting ||
    _Action.exportIcs ||
    _Action.openLiveOrReplay => prepareAppAction(request, valid, guide),
    _Action.download ||
    _Action.downloadSubmission ||
    _Action.upload ||
    _Action.submitAssignment ||
    _Action.preview ||
    _Action.open ||
    _Action.createFolder ||
    _Action.rename ||
    _Action.move ||
    _Action.copy ||
    _Action.recycle ||
    _Action.restore ||
    _Action.deleteForever ||
    _Action.createShare ||
    _Action.updateShare ||
    _Action.cancelShare ||
    _Action.copyLink ||
    _Action.saveReceived ||
    _Action.downloadReceived ||
    _Action.printSubmit ||
    _Action.printCancel ||
    _Action.exportPpt ||
    _Action.deleteScan => _file(request, valid),
  };

  Future<RecordRead> _read(
    RecordScope source,
    _Valid valid, {
    bool force = false,
  }) async {
    final feature = source.feature;
    if (feature != null &&
        !featureAudience(feature).matches(store.accountScopeSnapshot)) {
      _changed();
    }
    final read = RecordRead(store, client, source, owner!, valid, force: force);
    await read.execute();
    if (!await valid() ||
        read.failed ||
        read.choose && source.term.isNotEmpty) {
      _changed();
    }
    return read;
  }

  Future<BridgeCatalogPage> _list(
    BridgeCatalogRequest request,
    _Valid valid,
  ) async {
    if (request.refresh == true) {
      final target = await _fresh(request.target!, valid);
      return _page([_row(request.target!, target.row, target.link != null)]);
    }
    final scope = request.scope!;
    if (scope == _Scope.campusGuide || scope == _Scope.appStatus) {
      return _guide(scope, valid);
    }
    final parent = request.target == null
        ? null
        : await _fresh(request.target!, valid);
    final source = parent == null
        ? _source(request)
        : parent.link?.fresh() ?? _changed();
    source.nestedFiles = true;
    final data = await _read(source, valid);
    final items = <BridgeCatalogRow>[];
    for (final (index, row) in data.rows.indexed) {
      if (scope == _Scope.profile && row.title != '院系') continue;
      if (scope == _Scope.credits && index != 0) continue;
      final operations =
          source.keys[index] ?? const <BridgeAiBusiness, Object>{};
      final link = source.links[index];
      final usable = operations.isNotEmpty || link != null;
      final identity = (
        source.kind == _Topic.boyaFit ? _Topic.boya : source.kind,
        operations.values.firstOrNull ?? link?.target,
      );
      final key = usable
          ? _keys.putIfAbsent(identity, () => 'entry_${++_sequence}')
          : 'row_${++_sequence}';
      if (usable) {
        _targets[key] = (
          source: source.fresh(),
          link: link,
          operations: operations,
          row: row,
        );
      }
      final folder =
          link != null &&
          const {
            _Topic.drive,
            _Topic.courseFiles,
            _Topic.classroom,
          }.contains(source.kind);
      items.add(_row(key, row, folder));
    }
    return BridgeCatalogPage(
      items: items,
      partial: data.partial,
      stale: data.stale,
    );
  }

  BridgeCatalogPage _page(List<BridgeCatalogRow> items) =>
      BridgeCatalogPage(items: items, partial: false, stale: false);
  BridgeCatalogRow _row(String key, AiCardRow row, bool folder) =>
      BridgeCatalogRow(
        key: key,
        title: row.title,
        summary: [row.timing, ?row.location, ?row.source].join(' · '),
        folder: folder,
      );

  Future<_Target> _fresh(String key, _Valid valid) async {
    final target = _targets[key] ?? _changed();
    final source = target.source.fresh();
    final data = await _read(source, valid, force: true);
    if (data.stale) _changed();
    final matches = data.rows.indexed.where((entry) {
      final (index, row) = entry;
      return target.row == row &&
          source.links[index]?.target == target.link?.target &&
          target.operations.entries.every(
            (op) => source.keys[index]?[op.key] == op.value,
          );
    });
    if (matches.length != 1) _changed();
    return target;
  }
}

RecordScope _source(BridgeCatalogRequest request) {
  final topic = switch (request.scope!) {
    _Scope.courses => _Topic.course,
    _Scope.grades || _Scope.credits => _Topic.grades,
    _Scope.boyaAvailable =>
      request.fitFree == true ? _Topic.boyaFit : _Topic.boya,
    _Scope.boyaEnrolled => _Topic.boyaChosen,
    _Scope.boyaProgress => _Topic.boyaProgress,
    _Scope.evaluations => _Topic.evaluation,
    _Scope.courseMaterials => _Topic.courseFiles,
    _Scope.profile => _Topic.profile,
    _Scope.campusCard => _Topic.card,
    _Scope.network => _Topic.traffic,
    _Scope.unreadMailCount => _Topic.mail,
    _Scope.exerciseProgress => _Topic.exerciseProgress,
    _Scope.finance => _Topic.finance,
    _Scope.fitness => _Topic.health,
    _Scope.bhpan => switch (request.view) {
      BridgeCatalogView.trash => _Topic.driveTrash,
      BridgeCatalogView.shares => _Topic.driveShares,
      null || BridgeCatalogView.directory => _Topic.drive,
      BridgeCatalogView.assignments ||
      BridgeCatalogView.classroom ||
      BridgeCatalogView.courses ||
      BridgeCatalogView.documents ||
      BridgeCatalogView.scans => _changed(),
    },
    _Scope.cloudPrint =>
      request.view == BridgeCatalogView.scans
          ? _Topic.printScans
          : _Topic.printDocuments,
    _Scope.spocFiles => switch (request.view) {
      BridgeCatalogView.assignments => _Topic.spoc,
      BridgeCatalogView.classroom => _Topic.classroom,
      null || BridgeCatalogView.courses => _Topic.courseFiles,
      BridgeCatalogView.trash ||
      BridgeCatalogView.shares ||
      BridgeCatalogView.directory ||
      BridgeCatalogView.documents ||
      BridgeCatalogView.scans => _changed(),
    },
    _Scope.campusGuide || _Scope.appStatus => _changed(),
  };
  return RecordScope(
    topic,
    term: request.term ?? '',
    allTerms: request.allTerms == true || request.scope == _Scope.credits,
  )..canRefreshCalendar = () => request.fitFree == true;
}
