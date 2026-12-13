import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../assistant_business.dart';

/// 普通对话保留发起提议的页面。独立办理没有页面，不读写对话。
final class BusinessTurn {
  BusinessTurn(
    this.turn,
    this.store,
    this.expected,
    this.current,
    this.tools, {
    this.page,
  });

  final BridgeAiTurn turn;
  final AiProfileStore store;
  final AiModelProfile expected;
  final bool Function() current;
  final AiTurnTools? tools;
  final BridgeAiConversation? page;
  BridgeAiBusinessStatus _status = BridgeAiBusinessStatus.skipped;

  Future<bool> _authorized() async {
    if (!current()) return false;
    try {
      final selected = (await store.loadBound()).profiles.firstOrNull;
      if (!current() ||
          selected == null ||
          selected.id != expected.id ||
          selected.name != expected.name ||
          selected.model != expected.model ||
          selected.baseUrl != expected.baseUrl ||
          selected.campusAccess != expected.campusAccess ||
          selected.fullAccess != expected.fullAccess)
        return false;
      final conversation = page;
      return conversation == null ||
          await turn.businessCurrent(conversation: conversation) && current();
    } on Object {
      return false;
    }
  }

  // 不读答复文本。发出提交后若没有最终回执，只能提示核对。
  void _report(AiPhase phase) {
    if (!current()) return;
    _status =
        const {
          AiPhase.applied: BridgeAiBusinessStatus.applied,
          AiPhase.declined: BridgeAiBusinessStatus.declined,
          AiPhase.partial: BridgeAiBusinessStatus.failed,
          AiPhase.failed: BridgeAiBusinessStatus.failed,
          AiPhase.unknown: BridgeAiBusinessStatus.unknown,
          AiPhase.submitting: BridgeAiBusinessStatus.unknown,
          AiPhase.cancelled: BridgeAiBusinessStatus.cancelled,
          AiPhase.skipped: BridgeAiBusinessStatus.skipped,
          AiPhase.handoff: BridgeAiBusinessStatus.handoff,
        }[phase] ??
        _status;
    tools?.onEvent?.call(AiActivity.business, phase);
  }

  Future<void> _record(BridgeAiConversation conversation) async {
    var saved = false;
    try {
      if (await _authorized()) {
        saved = await turn.recordBusiness(
          conversation: conversation,
          status: _status,
        );
      }
    } on Object {
      // 业务已经结束。保存失败只告知界面，不能再次发出办理请求。
    }
    if (current()) tools?.onBusinessHistory?.call(saved);
  }

  Future<String> run(
    AssistantBusiness business,
    AiBusinessInteraction interaction,
    String prompt,
    BusinessSources sources,
    BridgeAiBusiness? proposed,
  ) async {
    _report(AiPhase.started);
    final operation = proposed ?? await turn.bindBusiness(prompt: prompt);
    if (!current()) return '已取消，未提交。';
    try {
      final decision = await turn.verifyBusiness(
        prompt: prompt,
        proposed: operation,
      );
      return await business.runVerified(
        decision,
        interaction,
        prompt: prompt,
        sources: sources,
        fullAccess: expected.fullAccess,
        current: _authorized,
        onPhase: _report,
      );
    } finally {
      final conversation = page;
      if (conversation != null && current()) await _record(conversation);
    }
  }
}
