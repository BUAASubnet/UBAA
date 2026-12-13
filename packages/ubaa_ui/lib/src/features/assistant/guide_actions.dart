import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/confirmation.dart';
import 'guide.dart';
import 'guide_knowledge.dart';
import 'guide_platform.dart';
import 'guide_shell.dart';

class GuideSession {
  const GuideSession({
    required this.shell,
    required this.full,
    required this.current,
    required this.navigate,
    this.prompt = '',
    this.readOnly = false,
    this.localPage,
    this.onPhase,
  });
  final GuideShell? Function() shell;
  final String prompt;
  final ValueChanged<AiPhase>? onPhase;
  final bool full, readOnly;
  final Future<bool> Function() current;
  final void Function(AssistantLink) navigate;
  final VoidCallback? Function(AiGuideCommand)? localPage;
}

/// 询问不产生副作用。操作前后独立复核模型接收方、账号、界面及权限。
AiGuideRun guideInteraction(
  BuildContext context,
  ValueNotifier<int> generation,
  GuideSession session,
) {
  final revision = generation.value;
  final route = ModalRoute.of(context);
  var consumed = false;
  return (plan, valid) async {
    if (consumed) return null;
    consumed = true;
    final command = plan.command;
    final shell = session.shell();
    bool active() =>
        context.mounted &&
        generation.value == revision &&
        route?.isCurrent == true &&
        (shell?.current() ?? true);
    Future<bool> current() async =>
        active() && await valid() && await session.current() && active();
    AiToolCard result(
      String message, {
      bool unknown = false,
      AiTaskLocalStatus? status,
    }) => AiToolCard(
      title: command.label,
      range: '本机',
      rows: const [],
      coverage: const [],
      unknown: unknown,
      note: message,
      status: status,
    );
    try {
      if (!await current()) return null;
      if (command.kind == AiGuideKind.query) {
        return guideReference(plan, query: session.prompt);
      }
      if (shell == null) return result('当前页面不提供这项能力。', unknown: true);
      if (command.kind == AiGuideKind.inspect) {
        final value = await shell.inspect(command);
        if (!await current()) return null;
        return result(value ?? '当前无法核实该设置。', unknown: value == null);
      }
      if (session.readOnly) return result('历史提问仅可查询。请重新发出操作请求。', unknown: true);
      if (!context.mounted) return null;
      final platform = GuidePlatform(
        context,
        generation,
        shell,
        current,
        active,
        onInteraction: () => session.onPhase?.call(AiPhase.interaction),
      );
      final effect = await _prepare(plan, session, shell, platform);
      if (!await current()) return null;
      if (effect == null) return result('当前账号或平台没有可核实的目标，未执行。', unknown: true);
      if (plan.confirm != null ||
          !session.full ||
          command == AiGuideCommand.disableTelemetry) {
        if (!context.mounted) return null;
        session.onPhase?.call(AiPhase.confirmation);
        final ok = await _confirm(context, plan, effect, generation);
        if (!ok) {
          session.onPhase?.call(AiPhase.declined);
          return result('已取消，未执行。', status: AiTaskLocalStatus.declined);
        }
      }
      if (!await current()) return null;
      final receipt = await effect.run();
      if (!context.mounted || revision != generation.value || !await valid()) {
        return null;
      }
      return result(
        receipt ?? '未取得完成回执，请先在对应页面核对。',
        unknown: receipt == null,
        status: receipt == null
            ? AiTaskLocalStatus.unknown
            : command.kind == AiGuideKind.open ||
                  command.kind == AiGuideKind.play
            ? AiTaskLocalStatus.handoff
            : AiTaskLocalStatus.applied,
      );
    } on GuideCancelled {
      session.onPhase?.call(AiPhase.declined);
      return result('已取消，未执行。', status: AiTaskLocalStatus.declined);
    } on Object {
      return result(
        '未能核实操作结果，请先查看原页面。',
        unknown: true,
        status: AiTaskLocalStatus.unknown,
      );
    }
  };
}

Future<bool> _confirm(
  BuildContext context,
  AiGuidePlan plan,
  GuideEffect effect,
  ValueNotifier<int> generation,
) =>
    plan.confirm?.call(effect.impact) ??
    uiConfirmIrreversible(
      context,
      title: plan.command.label,
      message: effect.impact,
      action: '确认执行',
      danger: effect.danger,
      generation: generation,
    );

Future<GuideEffect?> _prepare(
  AiGuidePlan plan,
  GuideSession session,
  GuideShell shell,
  GuidePlatform platform,
) async {
  final c = plan.command;
  if (c.kind == AiGuideKind.play) return platform.play(plan);
  if (c == AiGuideCommand.exportAgenda) return platform.export(plan);
  if (c.kind == AiGuideKind.open) {
    final local = session.localPage?.call(c);
    final link = c == AiGuideCommand.course
        ? await platform.course(plan)
        : shell.destination(c);
    if (local != null || link != null) {
      final title = link?.label ?? c.label;
      return GuideEffect('将打开「$title」。只切换页面，不会修改设置或提交业务。', () async {
        if (local != null) {
          local();
        } else {
          session.navigate(link!);
        }
        return '本轮结束后打开「$title」。';
      });
    }
  }
  return shell.effect(c);
}

/// 只使用实时报出的首选配置，避免确认框等待期间沿用撤销前的授权。
Future<bool> guideRecipient(
  AiService service,
  AiModelProfile expected,
  bool Function() active,
) async {
  if (!active()) return false;
  final now = (await service.profiles()).firstOrNull;
  return active() &&
      now != null &&
      now.id == expected.id &&
      now.name == expected.name &&
      now.model == expected.model &&
      now.baseUrl == expected.baseUrl &&
      now.fullAccess == expected.fullAccess &&
      now.campusAccess == expected.campusAccess;
}

Future<void> finishGuideNavigation(
  BuildContext context,
  AiService service,
  AiModelProfile profile,
  bool Function() active,
  VoidCallback go,
) async {
  final route = ModalRoute.of(context);
  try {
    if (await guideRecipient(
      service,
      profile,
      () => active() && route?.isCurrent == true,
    )) {
      go();
    }
  } on AiException {
    return;
  }
}
