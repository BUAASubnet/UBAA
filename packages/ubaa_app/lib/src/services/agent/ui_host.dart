import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../bridge/agenda/models.dart' show toConnectionMode;
import '../../bridge/live_bridge_writes.dart';
import '../../store/resource_keys.dart';
import '../../store/resource_store.dart';
import '../../write/cgyy_validation.dart';
import '../assistant_business.dart';

final class UiHost {
  UiHost(this.business, this.store, this.ui, this.valid);
  final AssistantBusiness business;
  final ResourceStore store;
  final AiBusinessInteraction ui;
  final Future<bool> Function() valid;
  static const kind = BridgeAgentReplyKind.interactiveInput;
  static const cancelled = BridgeAgentReply(kind: kind);

  Future<BridgeAgentReply> collect(BridgeInteractiveRequest request) async {
    if (!await valid()) return cancelled;
    switch (request.kind) {
      case BridgeInteractiveKind.question:
        throw StateError('澄清问题应由对话处理');
      case BridgeInteractiveKind.scan:
        return _scan();
      case BridgeInteractiveKind.exercise:
        return _exercise();
      case BridgeInteractiveKind.hangzhouCancel:
        final reason = await ui.reason?.call(_label(request.space!));
        return reason == null || reason.trim().isEmpty
            ? cancelled
            : BridgeAgentReply(kind: kind, reason: reason);
      case BridgeInteractiveKind.venue:
        return _venue(request);
    }
  }

  String _label(BridgeAgentSpace row) =>
      '${row.campus} · ${row.building} · ${row.title}\n${row.start} 至 ${row.end}';

  Future<BridgeAgentReply> _venue(BridgeInteractiveRequest request) async {
    final row = request.space!;
    final slot = row.segment!.split(':');
    final action = CgyyReserveAction(
      venueSiteId: int.parse(row.site!),
      reservationDate: row.start.substring(0, 10),
      spaceId: int.parse(row.id),
      timeId: int.parse(slot.first),
      timeOrdinal: int.parse(slot[1]),
      venueSpaceGroupId: int.tryParse(slot.last),
      eligibility: ActionEligibility.allowed,
    );
    final actions = List<CgyyReserveAction>.unmodifiable([action]);
    final label = [
      _label(row),
      for (final conflict in request.conflicts) '冲突：$conflict',
      '提交后将申请预约该时段。',
    ].join('\n');
    final writes = business.writes;
    if (row.provider == 'hangzhou') {
      final input = await ui.hangzhou?.call((
        actions: actions,
        label: label,
        captcha: () async {
          if (!await valid()) throw const AiException('操作已取消');
          return writes.hangzhouCgyyCaptcha();
        },
      ));
      if (input == null || !identical(input.actions.singleOrNull, action))
        return cancelled;
      return BridgeAgentReply(
        kind: kind,
        hangzhou: mapHangzhouCgyyRequest(
          validateHangzhouCgyySubmitInput(input),
        ),
      );
    }
    final input = await ui.venue?.call((
      actions: actions,
      label: label,
      route: ConnectionMode.values.byName(row.route),
      purposes: (refresh) async {
        if (!await valid()) throw const AiException('操作已取消');
        return writes.fetchCgyyPurposes(forceRefresh: refresh);
      },
    ));
    if (input == null || !identical(input.actions.singleOrNull, action))
      return cancelled;
    return BridgeAgentReply(
      kind: kind,
      beijing: mapCgyySubmitRequest(validateCgyySubmitInput(input)),
    );
  }

  Future<FeatureResult> _read(CoreSlotId key) async {
    final data = await business.client.fetchCoreSlot(key, forceRefresh: true);
    if (!await valid() ||
        data is! FeatureResult ||
        data.error != null ||
        data.resolvedRoute == null ||
        data.evidence?.complete == false ||
        (data.evidence != null && data.evidence!.origin != DataOrigin.online))
      throw const AiException('无法取得最新业务状态');
    return data;
  }

  Future<BridgeAgentReply> _exercise() async {
    final data = await _read(CoreSlotId.ygdk);
    final options = data.details.where((row) {
      final action = row.action<YgdkSubmitAction>();
      final item = row.presentation;
      return item is YgdkItemPresentation &&
          action != null &&
          action.hasCanonicalTarget &&
          action.itemId == item.itemId;
    }).toList();
    if (options.isEmpty) return cancelled;
    final input = await ui.sport?.call(options);
    if (input == null ||
        !options.any(
          (row) => identical(row.action<YgdkSubmitAction>(), input.action),
        ))
      return cancelled;
    return BridgeAgentReply(
      kind: kind,
      exercise: mapYgdkSubmitRequest(input),
      route: toConnectionMode(data.resolvedRoute!),
    );
  }

  Future<BridgeAgentReply> _scan() async {
    final data = await _read(CoreSlotId.signinToday);
    final now = homeCampusTime(store.currentTimestamp());
    final options = [
      for (final row in data.details)
        if (row.presentation case SigninPresentation course
            when course.actionTarget?.trim().isNotEmpty == true &&
                signinPhase(course, now) == SigninPhase.open)
          (course: course, title: row.title),
    ];
    if (options.isEmpty) return cancelled;
    final labels = [
      for (final option in options)
        '${option.title} · ${option.course.classBeginTime} 至 ${option.course.classEndTime}',
    ];
    final index = await ui.choose(AiBusinessSelection('扫码后将提交课堂签到', labels));
    if (index == null || index < 0 || index >= options.length || !await valid())
      return cancelled;
    final target = options[index].course.actionTarget!.trim();
    final qr = await ui.scan?.call(target, valid);
    if (qr == null) return cancelled;
    return BridgeAgentReply(
      kind: kind,
      qr: qr,
      courseId: target,
      route: toConnectionMode(data.resolvedRoute!),
    );
  }
}

final class UiAppActions {
  AssistantAction? _pending;
  Future<BridgeAgentReply> runAppAction(
    BridgeAppRequest request,
    Future<bool> Function() valid,
    AssistantHostActions? host,
    bool readOnly,
  ) async {
    const kind = BridgeAgentReplyKind.appAction;
    const rejected = BridgeAgentReply(
      kind: kind,
      result: BridgeAppResult.rejected,
    );
    if (host == null || !await valid()) return rejected;
    final prepare =
        request.action == BridgeAppAction.updateSetting ||
        request.action == BridgeAppAction.exportIcs;
    if (readOnly && (prepare || request.action == BridgeAppAction.execute))
      return rejected;
    final pending = _pending;
    _pending = null;
    try {
      final action = await switch (request.action) {
        BridgeAppAction.execute => Future<AssistantAction?>.value(pending),
        BridgeAppAction.openPage => host.openPage(request.page!),
        BridgeAppAction.updateSetting => host.updateSetting(
          request.setting!,
          request.value!,
        ),
        BridgeAppAction.exportIcs => host.exportIcs(
          request.from,
          request.through,
          request.includeCompleted,
        ),
        BridgeAppAction.openLiveOrReplay => host.openLiveOrReplay(
          request.name!,
          request.session,
          replay: request.value == 'replay',
        ),
      };
      if (action == null || !await valid()) return rejected;
      if (prepare) {
        _pending = action;
        return BridgeAgentReply(
          kind: kind,
          result: BridgeAppResult.prepared,
          impact: action.impact,
        );
      }
      return BridgeAgentReply(
        kind: kind,
        result: await action.run() == null
            ? BridgeAppResult.unknown
            : BridgeAppResult.verified,
      );
    } on AssistantCancelled {
      return rejected;
    }
  }
}
