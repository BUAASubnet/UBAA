import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../ygdk/access.dart';

import '../../shared/dialogs/scope_boundary.dart';
import '../../write/cgyy/form.dart';
import '../../write/cgyy/draft.dart';
import '../../write/cgyy/hangzhou_form.dart';
import '../../write/ygdk/form.dart';

/// 当前页失效时连同候选、确认框一起关闭；不把本机目标拼到下一轮提示词。
AiBusinessInteraction businessInteraction(
  BuildContext context,
  ValueNotifier<int> generation,
  ({bool Function() active, Future<AiMemorySnapshot> Function()? seatMemory})
  turn, {
  Future<AiBusinessLocation?> Function()? location,
  AiBusinessScan? scan,
  AiBusinessFiles? files,
  required YgdkDetailAccess sport,
}) {
  final (:active, :seatMemory) = turn;
  final route = ModalRoute.of(context);
  bool current() => context.mounted && active() && route?.isCurrent == true;
  Future<T?> dialog<T>(WidgetBuilder builder) async {
    if (!current()) return null;
    final result = await showDialog<T>(
      context: context,
      builder: (context) =>
          UiScopeBoundary(generation: generation, child: builder(context)),
    );
    return current() ? result : null;
  }

  return AiBusinessInteraction(
    seatRank: seatMemory == null
        ? null
        : () => _localSeatRank(seatMemory, current),
    dismiss: () {
      if (context.mounted && active()) generation.value++;
    },
    files: files == null
        ? null
        : (kind, check, {criteria}) async => current()
              ? await files(kind, check, criteria: criteria)
              : '已取消，未执行。',
    location: location == null
        ? null
        : () async => current() ? await location() : null,
    scan: scan == null
        ? null
        : (target, check) async => current()
              ? await scan(target, () async => current() && await check())
              : null,
    sport: sport.pickPhoto == null
        ? null
        : (items) async {
            if (!current()) return null;
            return uiCollectYgdkForm(
              context,
              items: items,
              initialAction: items.singleOrNull?.action<YgdkSubmitAction>(),
              onPickPhoto: sport.pickPhoto,
              onCapturePhoto: sport.capturePhoto,
              generationSignal: generation,
            );
          },
    venue: (request) async {
      if (!current()) return null;
      final draft = CgyyFormDraft();
      try {
        return await uiCollectCgyyReservation(
          context,
          request.action,
          [request.action],
          formContext: CgyyFormContext(
            draft: draft,
            generationSignal: generation,
            loadPurposes: request.purposes,
            route: request.route,
          ),
          selectionLabel: request.label,
        );
      } finally {
        draft.dispose();
      }
    },
    hangzhou: (request) async {
      if (!current()) return null;
      return uiCollectHangzhouCgyyReservation(
        context,
        actions: [request.action],
        selectionLabel: request.label,
        loadCaptcha: request.captcha,
        generationSignal: generation,
      );
    },
    choose: (request) => dialog<int>((context) => _choices(context, request)),
    confirm: (operation, title) async =>
        await dialog<bool>((context) => _confirm(context, operation, title)) ??
        false,
    reason: () async => current()
        ? await uiAskHangzhouCgyyCancelReason(
            context,
            generationSignal: generation,
          )
        : null,
  );
}

Widget _choices(
  BuildContext context,
  AiBusinessSelection request,
) => AlertDialog(
  title: Text(request.operation),
  content: SizedBox(
    width: 420,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          request.submit
              ? '已开启全部权限。选择下方目标即申请${request.operation}，请核对操作和目标。'
              : '请核对操作和目标后选择。',
        ),
        if (request.choices.isEmpty) const Text('本页没有可办理的目标。'),
        if (request.page > 1 || request.hasMore)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: '上一页',
                onPressed: request.page > 1
                    ? () => Navigator.pop(
                        context,
                        AiBusinessSelection.previousPage,
                      )
                    : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Text('第 ${request.page} 页'),
              IconButton(
                tooltip: '下一页',
                onPressed: request.hasMore
                    ? () => Navigator.pop(context, AiBusinessSelection.nextPage)
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        const SizedBox(height: 12),
        Flexible(
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: request.choices.length,
            separatorBuilder: (_, _) => const Divider(),
            itemBuilder: (context, index) => ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(request.choices[index]),
              trailing: request.submit ? null : const Icon(Icons.chevron_right),
              subtitle: request.submit
                  ? Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton(
                        onPressed: () => Navigator.pop(context, index),
                        child: Text('立即${request.operation}'),
                      ),
                    )
                  : null,
              onTap: request.submit
                  ? null
                  : () => Navigator.pop(context, index),
            ),
          ),
        ),
      ],
    ),
  ),
  actions: [
    TextButton(
      onPressed: () => Navigator.pop(context),
      child: const Text('取消'),
    ),
  ],
);

Widget _confirm(BuildContext context, String operation, String title) =>
    AlertDialog(
      title: Text('确认$operation？'),
      scrollable: true,
      content: Text(title),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text('确认$operation'),
        ),
      ],
    );

/// 只用用户保存的选座偏好作同等合格候选的排序依据。原文不进入提议、对话或回执。
Future<AiSeatRank?> _localSeatRank(
  Future<AiMemorySnapshot> Function() read,
  bool Function() current,
) async {
  if (!current()) return null;
  try {
    final snapshot = await read();
    if (!current() || !snapshot.enabled) return null;
    const topics = {'选座', '选座偏好', '座位偏好', '图书馆选座', '图书馆座位'};
    final hints = snapshot.items
        .where(
          (item) =>
              item.kind == AiMemoryKind.preference &&
              !item.inferred &&
              topics.contains(item.topic.trim()) &&
              item.text.trim().isNotEmpty,
        )
        .toList();
    if (hints.isEmpty) return null;
    hints.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    // 仅与实际馆、楼层、分区、座位名称或座号相同的值参与排序。
    final preference = hints.first.text.trim();
    return (facts) => facts.values.contains(preference) ? 1 : 0;
  } on AiException {
    return null;
  }
}
