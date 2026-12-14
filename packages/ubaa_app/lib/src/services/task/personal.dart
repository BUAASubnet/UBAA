import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../assistant_memories.dart' show MemoryStudyData;

/// 本机核对当前记忆。用户同意前不把候选标题、内容或记录标识交给模型。
final class PersonalTask {
  const PersonalTask(
    this.service,
    this.tools,
    this.profile,
    this._ask,
    this.current,
  );
  final AiService service;
  final AiTurnTools tools;
  final AiModelProfile profile;
  final Future<T> Function<T>(
    BridgeTaskNeed,
    T,
    AiTaskEvent Function(void Function(T)),
  )
  _ask;
  final bool Function() current;
  Future<BridgeTaskReply> run(
    BridgeTaskNeed need,
    Future<bool> Function() valid,
  ) async {
    if (!await valid()) return _localReply(BridgeTaskLocalStatus.cancelled);
    return need.kind == BridgeTaskNeedKind.memory
        ? _memory(need, valid)
        : _guide(need, valid);
  }

  Future<BridgeTaskReply> _memory(
    BridgeTaskNeed need,
    Future<bool> Function() valid,
  ) async {
    final plan = need.memory!;
    final store = service.memories;
    final list = await store.read();
    if (!await valid()) return _localReply(BridgeTaskLocalStatus.cancelled);
    if (!list.enabled)
      return _noteResult('个人记忆已关闭。可在助手设置中启用。', BridgeTaskLocalStatus.skipped);
    if (plan.operation == BridgeTaskMemoryOp.save)
      return _saveNote(need, store, valid);
    final subject = plan.topic?.trim();
    final items = list.items
        .where(
          (item) =>
              (plan.kind == null || item.kind.name == plan.kind!.name) &&
              (subject == null ||
                  item.topic.contains(subject) ||
                  item.study?.course?.contains(subject) == true),
        )
        .toList();
    if (items.isEmpty)
      return _noteResult('没有找到匹配的个人记忆。', BridgeTaskLocalStatus.skipped);
    final index = items.length == 1
        ? 0
        : await _ask<int?>(
            need,
            null,
            (reply) => AiTaskOptions(
              AiBusinessSelection('选择一条记忆', [
                for (final item in items)
                  '${item.topic} · ${String.fromCharCodes(item.text.runes.take(48))}',
              ]),
              reply,
            ),
          );
    if (index == null || index < 0 || index >= items.length || !await valid())
      return _localReply(BridgeTaskLocalStatus.cancelled);
    final item = items[index];
    final forget = plan.operation == BridgeTaskMemoryOp.forget;
    final target = '${item.topic}\n${item.text}';
    if (!forget &&
        (service.sensitiveInput(item.text) ||
            item.text.contains('://') ||
            item.text.runes.length > 2000)) {
      return _noteResult(
        '此条记忆包含链接、敏感内容或过长，未发送。',
        BridgeTaskLocalStatus.skipped,
      );
    }
    final allowed = await _ask(
      need,
      false,
      (reply) => AiTaskApproval(
        forget ? '删除记忆' : '本次引用记忆',
        forget
            ? '$target\n删除后无法在这里恢复。'
            : '$target\n只将这条正文发给 ${profile.name}（${Uri.parse(profile.baseUrl).host}）。本次不保存问答明细。',
        reply,
        accept: forget ? '确认删除' : '同意发送',
        reject: '取消',
      ),
    );
    if (!allowed) return _localReply(BridgeTaskLocalStatus.declined);
    if (!await valid()) return _localReply(BridgeTaskLocalStatus.cancelled);
    final fresh = await store.read();
    if (!fresh.enabled ||
        !fresh.items.any(
          (v) =>
              v.id == item.id &&
              v.kind == item.kind &&
              v.updatedAt == item.updatedAt &&
              v.topic == item.topic &&
              v.text == item.text,
        ) ||
        !await valid()) {
      return _noteResult('记忆或权限已经变化，请重新选择。', BridgeTaskLocalStatus.skipped);
    }
    if (!forget)
      return BridgeTaskReply(
        kind: BridgeTaskReplyKind.local,
        reads: const [],
        recalled: item.text,
      );
    await store.delete(item.id);
    return _noteResult('已删除「${item.topic}」。', BridgeTaskLocalStatus.applied);
  }

  Future<BridgeTaskReply> _saveNote(
    BridgeTaskNeed need,
    AiMemoryService store,
    Future<bool> Function() valid,
  ) async {
    final note = need.memory!;
    final study = note.study?.toDomain();
    final kind = AiMemoryKind.values.byName(note.kind!.name);
    final labels = [
      switch (kind) {
        AiMemoryKind.preference => '偏好',
        AiMemoryKind.goal => '目标',
        AiMemoryKind.learningExperience => '学习经历',
      },
      note.topic!,
      note.text!,
      if (study?.studyWindow case final window?)
        '每天 ${_clock(window.$1)} 至 ${_clock(window.$2)} 复习',
      if (study?.seating case final s?)
        '选座：${[?s.library, ?s.floor, ?s.area, ?s.name, ?s.seat].join(' · ')}',
      ?study?.course,
      ?study?.term,
      ?study?.dueDate,
      if (study?.progress case final progress?) '进度 $progress%',
      if (study?.status case final goal?)
        switch (goal) {
          AiGoalStatus.active => '进行中',
          AiGoalStatus.paused => '已暂停',
          AiGoalStatus.completed => '已完成',
        },
      if (study?.favorite == true) '收藏',
      if (study?.difficulty == true) '薄弱点',
      if (study?.followUp == true) '开启跟进提醒',
    ];
    final accepted = await _ask(
      need,
      false,
      (reply) => AiTaskApproval(
        '保存到个人记忆',
        labels.join('\n'),
        reply,
        accept: '确认保存',
        reject: '不保存',
      ),
    );
    if (!accepted) return _localReply(BridgeTaskLocalStatus.declined);
    if (!await valid()) return _localReply(BridgeTaskLocalStatus.cancelled);
    await store.save(
      kind: kind,
      topic: note.topic!,
      text: note.text!,
      study: study,
    );
    return _noteResult('已保存「${note.topic}」。', BridgeTaskLocalStatus.applied);
  }

  BridgeTaskReply _noteResult(String message, BridgeTaskLocalStatus state) {
    if (current())
      tools.onCard(
        AiToolCard(
          title: '个人记忆',
          range: '本机',
          rows: const [],
          coverage: const [],
          unknown: false,
          note: message,
        ),
      );
    return _localReply(state, summary: message);
  }

  Future<BridgeTaskReply> _guide(
    BridgeTaskNeed need,
    Future<bool> Function() valid,
  ) async {
    final plan = need.guide!;
    final command = AiGuideCommand.values.byName(plan.command.name);
    if (!await valid()) return _localReply(BridgeTaskLocalStatus.cancelled);
    final card = await tools.guide!(
      AiGuidePlan(
        command: command,
        section: plan.section,
        course: plan.course,
        session: plan.session,
        from: plan.from,
        through: plan.through,
        includeCompleted: plan.includeCompleted,
        confirm: (effect) => _ask(
          need,
          false,
          (reply) => AiTaskApproval(
            command.label,
            effect,
            reply,
            accept: '确认执行',
            reject: '取消',
          ),
        ),
      ),
      valid,
    );
    if (card == null || !await valid())
      return _localReply(BridgeTaskLocalStatus.cancelled);
    tools.onCard(card);
    final status =
        card.status ??
        (card.unknown ? AiTaskLocalStatus.skipped : AiTaskLocalStatus.shown);
    return _localReply(
      BridgeTaskLocalStatus.values.byName(status.name),
      summary: _guideSummary(card),
    );
  }
}

String? _guideSummary(AiToolCard card) {
  final parts = <String>[
    if (card.note case final note? when note.trim().isNotEmpty) note.trim(),
    for (final row in card.rows.take(15))
      [
        row.title,
        if (row.timing.trim().isNotEmpty) row.timing.trim(),
        if (row.location case final loc? when loc.trim().isNotEmpty) loc.trim(),
      ].join('：'),
  ];
  return parts.isEmpty ? null : parts.join('；');
}

String _clock(int minute) =>
    '${minute ~/ 60}:${(minute % 60).toString().padLeft(2, '0')}';
BridgeTaskReply _localReply(BridgeTaskLocalStatus status, {String? summary}) =>
    BridgeTaskReply(
      kind: BridgeTaskReplyKind.local,
      reads: const [],
      localStatus: status,
      localSummary: summary,
    );
