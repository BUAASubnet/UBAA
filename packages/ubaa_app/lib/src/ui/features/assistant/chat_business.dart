import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../write_callbacks.dart' show YgdkPhotoPicker;

import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/dialogs/sheet.dart';
import '../../write/cgyy/form.dart';
import '../../write/cgyy/draft.dart';
import '../../write/cgyy/hangzhou_form.dart';
import '../../write/ygdk/form.dart';

/// 当前页失效时连同候选、确认框一起关闭；不把本机目标拼到下一轮提示词。
AiBusinessInteraction businessInteraction(
  BuildContext context,
  ValueNotifier<int> generation,
  bool Function() active, {
  AiBusinessScan? scan,
  YgdkPhotoPicker? pickSportPhoto,
  YgdkPhotoPicker? captureSportPhoto,
  Future<CgyyReservationDefaults?> Function()? loadCgyyDefaults,
  Future<void> Function(CgyyReservationDefaults)? saveCgyyDefaults,
}) {
  final route = ModalRoute.of(context);
  bool current() => context.mounted && active() && route?.isCurrent == true;

  return AiBusinessInteraction(
    dismiss: () {
      if (context.mounted && active()) generation.value++;
    },
    scan: scan == null
        ? null
        : (target, check) async => current()
              ? await scan(target, () async => current() && await check())
              : null,
    sport: (items) async {
      if (!current()) return null;
      return uiCollectYgdkForm(
        context,
        items: items,
        initialAction: items.singleOrNull?.submitAction(writesEnabled: true),
        onPickPhoto: pickSportPhoto,
        onCapturePhoto: captureSportPhoto,
        generationSignal: generation,
      );
    },
    venue: (request) async {
      if (!current()) return null;
      final draft = CgyyFormDraft();
      try {
        return await uiCollectCgyyReservation(
          context,
          request.actions.first,
          request.actions,
          initialSelection: request.actions,
          formContext: CgyyFormContext(
            draft: draft,
            generationSignal: generation,
            loadPurposes: request.purposes,
            loadDefaults: loadCgyyDefaults,
            saveDefaults: saveCgyyDefaults,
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
        actions: request.actions,
        selectionLabel: request.label,
        loadCaptcha: request.captcha,
        generationSignal: generation,
      );
    },
    choose: (request) async {
      if (!current()) return null;
      final result = await showUiSheet<int>(
        context,
        builder: (context) => UiScopeBoundary(
          generation: generation,
          child: _choices(context, request),
        ),
      );
      return current() ? result : null;
    },
    confirm: (operation, title) async {
      if (!current()) return false;
      final confirmed = await uiConfirmIrreversible(
        context,
        title: '确认$operation？',
        message: title,
        action: '确认$operation',
        scrollable: true,
        generation: generation,
      );
      return current() && confirmed;
    },
    reason: (target) async => current()
        ? await uiAskHangzhouCgyyCancelReason(
            context,
            target: target,
            generationSignal: generation,
          )
        : null,
  );
}

Widget _choices(BuildContext context, AiBusinessSelection request) =>
    UiSheetBody(
      title: request.operation,
      subtitle: '请核对操作和目标后选择。',
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
      children: [
        for (var index = 0; index < request.choices.length; index++) ...[
          if (index > 0) const Divider(height: 1),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(request.choices[index]),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.pop(context, index),
          ),
        ],
      ],
    );
