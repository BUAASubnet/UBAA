import 'package:ubaa_domain/ubaa_domain.dart';
import '../../bridge/bridge_adapter.dart';
import '../../controller/error_mapper.dart';
import '../../session/app_session_writes.dart';
import '../../store/resource_keys.dart';
import 'targets.dart';

part 'orders.dart';

const businessChanged = '可办理的目标或资格已变化，未提交。请重新选择。';
const businessCancelled = '已取消，未提交。';
const businessUnknown = '提交结果未确认，请先在对应业务中只读核对，勿重复提交。';

typedef BusinessCurrent = Future<bool> Function();

/// 操作和参数均在当前会话内生成，界面只获得展示内容和本轮序号。
final class BusinessChoice {
  BusinessChoice(
    this.key,
    this.label,
    this.send, {
    required this.facts,
    this.verify,
  });
  final Object key;
  final String label;
  final AiBusinessFacts facts;
  final Future<String> Function(String? reason) send;
  final Future<String?> Function()? verify;
}

final class BusinessJob {
  BusinessJob(this.client, this.writes, this.ui, this.current);
  AiPhase outcome = AiPhase.skipped;
  final BridgeSessionClient client;
  final AppSessionWrites writes;
  final AiBusinessInteraction ui;
  final BusinessCurrent current;
  int page = 1;
  bool more = false;
  Future<T> pick<T>(
    String title,
    List<T> values,
    String Function(T) label,
  ) async {
    if (!await current()) throw const AiException(businessCancelled);
    if (values.isEmpty) throw AiException('没有可用的「$title」候选，未提交。');
    if (values.length == 1) return values.first;
    final labels = values.map(label).toList();
    final index = await ui.choose(AiBusinessSelection(title, labels));
    if (index == null) outcome = AiPhase.declined;
    if (index == null ||
        index < 0 ||
        index >= values.length ||
        !await current())
      throw const AiException(businessCancelled);
    if (labels[index].trim().isEmpty ||
        labels.where((v) => v == labels[index]).length != 1)
      throw const AiException('目标不明确，未提交。');
    return values[index];
  }

  Future<FeatureResult> read(Object key) async {
    if (!await current()) throw const AiException(businessCancelled);
    final data = key is CoreSlotId
        ? await client.fetchCoreSlot(key, forceRefresh: true)
        : await client.fetchDynamicSlot(
            key as DynamicResourceKey,
            forceRefresh: true,
          );
    if (!await current()) throw const AiException(businessCancelled);
    if (data is! FeatureResult ||
        data.error != null ||
        data.evidence?.complete == false ||
        data.resolvedRoute == null ||
        (data.evidence != null && data.evidence!.origin != DataOrigin.online)) {
      if (data is FeatureResult && data.error != null) throw data.error!;
      throw const AiException('无法取得最新的业务状态，未提交。');
    }
    if (data.pagination case final paging?) {
      final requested = switch (key) {
        LibbookBookingsKey() => key.page,
        CgyyOrdersKey() => key.page + 1,
        BykcCoursesKey() => key.page,
        _ => page,
      };
      if (paging.page != requested) throw const AiException(businessChanged);
      more = paging.hasMore ?? (page < paging.effectiveTotalPages);
    }
    return data;
  }

  Future<String> submit(Future<ActionResult> Function() send) {
    return receipt(send());
  }

  Future<String> receipt(Future<ActionResult> pending) async {
    final result = await pending;
    outcome = AiPhase.failed;
    if (result.issue case final issue?) {
      if (issue.action == UiErrorAction.verify ||
          issue.code == UbaaErrorCode.outcomeUnknown ||
          issue.code == UbaaErrorCode.timeout ||
          issue.code == UbaaErrorCode.networkError) {
        outcome = AiPhase.unknown;
        return businessUnknown;
      }
    }
    if (!result.success)
      return '办理失败：${result.issue?.message ?? result.message}';
    outcome = AiPhase.applied;
    final number =
        result.cgyyReceipt?.orderId ?? result.hangzhouReceipt?.orderId;
    return businessLabel([
      result.message.isEmpty ? '已完成。' : result.message,
      if (number != null && number > 0) '订单号：$number',
      if (result.ygdkReceipt case final item? when item.isValid)
        '打卡记录：${item.recordId}',
    ]);
  }

  Future<String> commit(
    Future<String> Function() send, {
    Future<String?> Function()? verify,
  }) async {
    if (!await current()) return businessCancelled;
    String value;
    try {
      value = await send();
    } on Object catch (error) {
      outcome = AiPhase.unknown;
      if (!await current()) return businessUnknown;
      final issue = UbaaErrorMapper.fromObject(error);
      if (issue.action == UiErrorAction.update ||
          issue.code == UbaaErrorCode.businessRejected) {
        outcome = AiPhase.failed;
        return issue.message;
      }
      value = businessUnknown;
    }
    if (!await current()) return businessUnknown;
    if (outcome != AiPhase.unknown || verify == null) return value;
    // 不重新调用写入。只展示本次重新读取的状态，不据此推断是哪次操作生效。
    try {
      final latest = await verify();
      if (latest != null && await current())
        return '$businessUnknown\n最新状态：$latest';
    } on Object {
      // 核对失败不覆盖原有的未知结果。
    }
    return businessUnknown;
  }
}
