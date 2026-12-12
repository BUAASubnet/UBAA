import 'package:clock/clock.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' show BridgeAiBusiness;
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/bridge_adapter.dart';
import '../controller/error_mapper.dart';
import '../session/app_session_writes.dart';
import '../store/resource_keys.dart';

import 'business/files.dart';
import 'business/targets.dart';

part 'business/courses.dart';
part 'business/ihome.dart';
part 'business/orders.dart';
part 'business/onsite.dart';
part 'business/seats.dart';
part 'business/venues.dart';

const _changed = '可办理的目标或资格已变化，未提交。请重新选择。';
const _cancelled = '已取消，未提交。';
const _unknown = '提交结果未确认，请先在对应业务中只读核对，勿重复提交。';

typedef _Current = Future<bool> Function();
typedef _Load = Future<List<_Choice>> Function();

/// 操作和参数均在当前会话内生成，界面只获得展示内容和本轮序号。
final class _Choice {
  _Choice(
    this.key,
    this.label,
    this.send, {
    this.verify,
    this.locate = false,
    this.reason = false,
  });
  final Object key;
  final String label;
  final Future<String> Function(AiBusinessLocation?, String?) send;
  final bool locate, reason;
  final Future<String?> Function()? verify;
}

final class AssistantBusiness {
  AssistantBusiness(
    this.client,
    this.writes, {
    required this.ihome,
    required this.report,
  });
  final BridgeSessionClient client;
  final AppSessionWrites writes;
  final IhomeService? Function() ihome;
  final void Function(UiError) report;
  bool _busy = false;

  Future<String> run(
    BridgeAiBusiness operation,
    AiBusinessInteraction ui, {
    required bool fullAccess,
    required Future<bool> Function() current,
  }) async {
    if (_busy) return '上一笔仍在办理，请先核对结果。';
    _busy = true;
    try {
      if (!await current()) return _cancelled;
      final job = _Job(this, ui, current, fullAccess);
      return await job.run(operation);
    } on AiException catch (error) {
      return error.message;
    } on Object catch (error) {
      final issue = UbaaErrorMapper.fromObject(error);
      if (await current()) report(issue);
      return '未提交。${issue.message}';
    } finally {
      _busy = false;
    }
  }
}

final class _Job {
  _Job(this.owner, this.ui, this.current, this.fullAccess);
  final AssistantBusiness owner;
  final AiBusinessInteraction ui;
  final _Current current;
  final bool fullAccess;
  int page = 1;
  bool more = false;
  AppSessionWrites get writes => owner.writes;
  BridgeSessionClient get client => owner.client;

  Future<String> run(BridgeAiBusiness op) => switch (op) {
    BridgeAiBusiness.loanRenew => choose(
      '续借图书',
      loans,
      consequence: WriteConsequences.loanRenew,
    ),
    BridgeAiBusiness.bykcSelect => choose('博雅选课', () => courses(op)),
    BridgeAiBusiness.bykcDeselect => choose(
      '博雅退选（名额可能被他人选走）',
      () => courses(op),
    ),
    BridgeAiBusiness.bykcSignIn => choose('博雅上课', () => courses(op)),
    BridgeAiBusiness.bykcSignOut => choose('博雅下课', () => courses(op)),
    BridgeAiBusiness.ihomeFollow ||
    BridgeAiBusiness.ihomeUnfollow ||
    BridgeAiBusiness.ihomeSupport ||
    BridgeAiBusiness.ihomeUnsupport => react(op),
    BridgeAiBusiness.seatCancel => choose(
      '取消座位预约',
      () => orders(op),
      consequence: WriteConsequences.seatCancel,
    ),
    BridgeAiBusiness.venueCancel => choose(
      '取消场馆或研讨室预约',
      () => orders(op),
      consequence: WriteConsequences.venueCancel,
    ),
    BridgeAiBusiness.hangzhouCancel => choose('取消杭州预约', () => orders(op)),
    BridgeAiBusiness.evaluation => choose('提交评教', evaluation),
    BridgeAiBusiness.scanSignin => signin(),
    BridgeAiBusiness.ygdk => sport(),
    BridgeAiBusiness.seatReserve => seat(),
    BridgeAiBusiness.venueReserve => venue(false),
    BridgeAiBusiness.hangzhouReserve => venue(true),
    final operation => handoffFile(operation, ui, current),
  };

  Future<T> pick<T>(
    String title,
    List<T> values,
    String Function(T) label,
  ) async {
    if (!await current()) throw const AiException(_cancelled);
    if (values.isEmpty) throw AiException('没有可用的「$title」候选，未提交。');
    final labels = values.map(label).toList();
    final index = await ui.choose(
      AiBusinessSelection(title, labels, submit: false),
    );
    if (index == null ||
        index < 0 ||
        index >= values.length ||
        !await current())
      throw const AiException(_cancelled);
    if (labels[index].trim().isEmpty ||
        labels.where((v) => v == labels[index]).length != 1)
      throw const AiException('目标不明确，未提交。');
    return values[index];
  }

  Future<FeatureResult> read(Object key) async {
    if (!await current()) throw const AiException(_cancelled);
    final data = key is CoreSlotId
        ? await client.fetchCoreSlot(key, forceRefresh: true)
        : await client.fetchDynamicSlot(
            key as DynamicResourceKey,
            forceRefresh: true,
          );
    if (data is! FeatureResult ||
        data.error != null ||
        data.evidence?.complete == false ||
        data.resolvedRoute == null ||
        (data.evidence != null && data.evidence!.origin != DataOrigin.online)) {
      if (data is FeatureResult && data.error != null) throw data.error!;
      throw const AiException('无法取得最新的业务状态，未提交。');
    }
    if (data.pagination case final paging?) {
      more = paging.hasMore ?? (page < paging.effectiveTotalPages);
    }
    return data;
  }

  Future<String?> records(DynamicResourceKey key) async {
    final result = await read(key);
    if (result.details.isEmpty) return null;
    return '当前记录（请比对）：${result.details.take(3).map((r) => businessLabel([r.title, r.subtitle])).join('；')}';
  }

  Future<String> receipt(Future<ActionResult> pending) async {
    final result = await pending;
    if (result.issue case final issue?) {
      if (await current()) owner.report(issue);
      if (issue.action == UiErrorAction.verify) return _unknown;
    }
    if (!result.success)
      return '办理失败：${result.issue?.message ?? result.message}';
    final number =
        result.cgyyReceipt?.orderId ?? result.hangzhouReceipt?.orderId;
    return businessLabel([
      result.message.isEmpty ? '已完成。' : result.message,
      if (number != null && number > 0) '订单号：$number',
      if (result.ygdkReceipt case final item? when item.isValid)
        '打卡记录：${item.recordId}',
    ]);
  }

  Future<String> choose(
    String operation,
    _Load load, {
    String? consequence,
  }) async {
    String submissionLabel(_Choice choice) =>
        consequence == null ? choice.label : '${choice.label}\n$consequence';
    late List<_Choice> choices;
    late _Choice selected;
    while (true) {
      more = false;
      choices = await load();
      if (!await current()) return _cancelled;
      if (choices.isEmpty && page == 1 && !more)
        return '目前没有可办理「$operation」的目标，未提交。';
      final index = await ui.choose(
        AiBusinessSelection(
          operation,
          [for (final c in choices) fullAccess ? submissionLabel(c) : c.label],
          submit: fullAccess,
          page: page,
          hasMore: more,
        ),
      );
      if (!await current() || index == null) return _cancelled;
      if (index == AiBusinessSelection.nextPage && more) {
        page++;
        continue;
      }
      if (index == AiBusinessSelection.previousPage && page > 1) {
        page--;
        continue;
      }
      if (index < 0 || index >= choices.length) return _cancelled;
      selected = choices[index];
      break;
    }
    if (choices.where((c) => c.label == selected.label).length != 1)
      return '无法区分同名目标，未提交。';
    final reason = selected.reason ? await ui.reason?.call() : null;
    if (selected.reason && (reason == null || reason.trim().isEmpty))
      return _cancelled;
    if (!await current()) return _cancelled;
    if (!fullAccess && !await ui.confirm(operation, submissionLabel(selected)))
      return _cancelled;
    if (!await current()) return _cancelled;
    final location = selected.locate ? await ui.location?.call() : null;
    if (selected.locate && location == null) return '本次需要前台定位，未取得位置，未提交。';
    if (!await current()) return _cancelled;
    final fresh = await load();
    final matched = fresh.where((c) => c.key == selected.key);
    if (matched.length != 1 ||
        matched.single.label != selected.label ||
        matched.single.locate != selected.locate)
      return _changed;
    return commit(
      () => matched.single.send(location, reason),
      verify: matched.single.verify,
    );
  }

  Future<String> commit(
    Future<String> Function() send, {
    Future<String?> Function()? verify,
  }) async {
    if (!await current()) return _cancelled;
    String value;
    try {
      value = await send();
    } on Object catch (error) {
      if (!await current()) return _unknown;
      final issue = UbaaErrorMapper.fromObject(error);
      owner.report(issue);
      if (issue.action == UiErrorAction.update ||
          issue.code == UbaaErrorCode.businessRejected)
        return issue.message;
      value = _unknown;
    }
    if (!await current()) return _unknown;
    if (value != _unknown || verify == null) return value;
    // 不重新调用写入。只展示本次重新读取的状态，不据此推断是哪次操作生效。
    try {
      final latest = await verify();
      if (latest != null && await current()) return '$_unknown\n最新状态：$latest';
    } on Object {
      // 核对失败不覆盖原有的未知结果。
    }
    return _unknown;
  }
}
