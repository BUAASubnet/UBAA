import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart' show SharedAccountBinding;

import 'assistant_agenda.dart';
import 'assistant_campus.dart';
import 'assistant_memories.dart';
import 'assistant_records.dart';
import 'records/intent.dart';

typedef ActiveAssistantTurn = ({
  BridgeAiTurn turn,
  SharedAccountBinding binding,
  String service,
  bool campusAccess,
  bool Function(String) usesKey,
});

/// 首次调用和校园许可接力共用原订阅的账号代次、接收方和资料窗口。
final class AssistantTurnTools {
  AssistantTurnTools({
    required this.active,
    required this.tools,
    required this.owner,
    required this.window,
    required this.recipient,
    required this.records,
    required this.campus,
    required this.memories,
    required this.current,
    required this.validateOwner,
  });
  final ActiveAssistantTurn active;
  final AiTurnTools? tools;
  final String owner;
  final RecordWindow window;
  final (String, String, bool) recipient;
  final AssistantRecords? records;
  final AssistantCampus? campus;
  final AccountMemories memories;
  Future<AiSeatPreference?> Function()? seatPreference;
  final bool Function() current;
  final Future<void> Function() validateOwner;

  Future<void> _bindReads(AiTurnTools tools, String prompt, String? id) async {
    final turn = active.turn;
    final selected = tools.record;
    final reader = records;
    if (selected != null && reader == null) {
      throw const AiException('本账号暂时无法读取所选资料');
    }
    if (reader != null && (selected != null || tools.recall == null)) {
      final scope = (
        owner,
        active.service,
        recipient,
        active.campusAccess,
        id,
        tools.agenda?.session ?? (id == null ? Object() : null),
        reader.store.sessionGeneration,
      );
      final scopeWindow = window.begin(
        scope,
        source: turn,
        calendarAccess:
            selected == null &&
            tools.recall == null &&
            (active.campusAccess || tools.campusQuery),
      );
      await reader.bind(turn, tools, prompt, owner, _valid, scopeWindow);
      if (!current()) return;
    }
    if (selected != null ||
        (!tools.campusQuery &&
            (!active.campusAccess || tools.recall != null))) {
      return;
    }
    final source = campus;
    if (source == null) {
      if (tools.campusQuery) throw const AiException('本账号暂时无法查询校园信息');
      return;
    }
    await source.bind(turn, owner, tools.campus, _valid, current);
  }

  Future<bool> _valid() async {
    await validateOwner();
    return current();
  }

  Future<void> bind(String prompt, String? id, {bool reads = true}) async {
    seatPreference = null;
    final tools = this.tools;
    if (tools == null) return;
    final turn = active.turn;
    if (reads) {
      await _bindReads(tools, prompt, id);
    }
    if (!current() || tools.record != null) return;
    if (id == null || tools.decide == null || tools.readOnly) return;
    try {
      final bound = await memories.bind(turn, tools, _valid, current);
      if (bound &&
          reads &&
          current() &&
          tools.onBusiness != null &&
          tools.recall == null &&
          tools.notice == null &&
          tools.agenda?.selection == null &&
          !tools.campusQuery &&
          tools.campus == null) {
        seatPreference = memories.seatPreference;
      }
    } on AiException {
      if (tools.recall != null) rethrow;
      await validateOwner();
    }
  }

  Future<void> observe(BridgeAiEvent event) async {
    if (!current()) return;
    await validateOwner();
    if (!current()) return;
    if (event.activity == BridgeAiActivity.memory &&
        (event.phase == BridgeAiPhase.saved ||
            event.phase == BridgeAiPhase.forgotten)) {
      memories.notifyChanged();
    }
    tools?.onEvent?.call(event.tool, event.status);
  }

  void card(BridgeAiCard card) {
    if (current()) {
      tools?.onCard(window.campus(active.turn, projectAiCard(card)));
    }
  }
}
