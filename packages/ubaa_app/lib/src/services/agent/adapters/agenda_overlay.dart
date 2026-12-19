import 'package:clock/clock.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../host_resources.dart';

Object? _value(AgendaOverlayDraft? value) => value == null
    ? null
    : (
        value.key.source,
        value.key.upstreamId,
        value.hidden,
        value.note,
        value.completionOverride,
        value.completedAt?.rfc3339,
      );

Object _snapshot(AgendaOverlay? row) =>
    (row?.updatedAt.rfc3339, row?.deletedAt?.rfc3339, _value(row?.value));

final class AgendaOverlayChange {
  AgendaOverlayChange(this.request, this.key, this.previous);
  final BridgeAgentAgenda request;
  final SchoolAgendaKey key;
  final AgendaOverlay? previous;

  static Future<BridgeAgentReply> prepare(
    AgendaService service,
    BridgeAgentAgenda request,
    AgentHostResourceStore resources,
  ) async {
    final key = SchoolAgendaKey(
      source: request.schoolSource!,
      upstreamId: request.id!,
    );
    final change = AgendaOverlayChange(
      request,
      key,
      await service.overlay(key),
    );
    final effects = [
      if (request.action == BridgeAgentAgendaAction.clearOverlay)
        '清除本地覆盖，恢复学校状态',
      if (request.completed case final done?) done ? '标为已完成' : '标为未完成',
      if (request.hidden case final hidden?) hidden ? '隐藏' : '取消隐藏',
      if (request.note case final note?) note.isEmpty ? '清除备注' : '备注：$note',
    ];
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.prepared,
      prepared: BridgeAgentPrepared(
        agenda: request,
        hostResourceToken: resources.put(change),
        confirmation: BridgeAgentConfirmation(
          target: request.title!,
          conflicts: const [],
          consequence: '${effects.join('、')}。仅更改本机状态，不影响学校系统',
        ),
      ),
    );
  }

  Future<BridgeAgentReply> submit(
    AgendaService service,
    Future<bool> Function() valid,
    void Function()? changed,
  ) async {
    final now = agendaTime(campusDate(clock.now()));
    final old = previous?.deletedAt == null ? previous?.value : null;
    Future<bool> current() async =>
        _snapshot(await service.overlay(key)) == _snapshot(previous) &&
        await valid();
    AgendaOverlayDraft? draft;
    if (request.action == BridgeAgentAgendaAction.clearOverlay) {
      await service.clearOverlay(key, now, beforeWrite: current);
    } else {
      draft = AgendaOverlayDraft(
        key: key,
        completionOverride:
            request.completed != null || old?.completionOverride == true,
        completedAt: switch (request.completed) {
          true => now,
          false => null,
          null => old?.completedAt,
        },
        hidden: request.hidden ?? old?.hidden ?? false,
        note: request.note == '' ? null : request.note ?? old?.note,
      );
      await service.setOverlay(draft, now, beforeWrite: current);
    }
    changed?.call();
    final read = await service.overlay(key);
    final verified =
        await valid() &&
        _value(read?.deletedAt == null ? read?.value : null) == _value(draft);
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.submitted,
      outcome: BridgeWriteOutcome(
        kind: verified
            ? BridgeWriteOutcomeKind.verified
            : BridgeWriteOutcomeKind.unknown,
        receipt: verified
            ? BridgeAgentReceipt(
                agendaId: key.upstreamId,
                schoolSource: key.source,
                title: request.title,
              )
            : null,
      ),
    );
  }
}
