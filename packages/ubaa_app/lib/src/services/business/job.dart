import 'package:clock/clock.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' show BridgeAiBusiness;
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../bridge/bridge_adapter.dart';
import '../../controller/error_mapper.dart';
import '../../session/app_session_writes.dart';
import '../../store/resource_keys.dart';
import '../../store/resource_store.dart';
import '../assistant_schedule.dart';
import 'targets.dart';
import 'period.dart';

export 'period.dart';

part 'selection.dart';
part 'conflicts.dart';
part 'orders.dart';

const businessChanged = '可办理的目标或资格已变化，未提交。请重新选择。';
const businessCancelled = '已取消，未提交。';
const businessUnknown = '提交结果未确认，请先在对应业务中只读核对，勿重复提交。';

typedef BusinessCurrent = Future<bool> Function();
typedef LoadChoices = Future<List<BusinessChoice>> Function();

/// 操作和参数均在当前会话内生成，界面只获得展示内容和本轮序号。
final class BusinessChoice {
  BusinessChoice(
    this.key,
    this.label,
    this.send, {
    required this.facts,
    this.verify,
    this.reason = false,
    this.course,
  });
  final ({DateTime start, int page, int id})? course;
  final Object key;
  final String label;
  final AiBusinessFacts facts;
  final Future<String> Function(String? reason) send;
  final bool reason;
  final Future<String?> Function()? verify;
}

final class BusinessJob {
  BusinessJob(
    this.client,
    this.writes,
    this.ihome,
    this.report,
    this.ui,
    this.current, {
    required this.criteria,
    this.onPhase,
    this.allowChoice = false,
    this.resources,
    this.seatPreference,
    this.reference,
    this.preferred = const [],
    this.latest = false,
  });
  final void Function(AiPhase)? onPhase;
  AiPhase outcome = AiPhase.skipped;
  final AiBusinessCriteria criteria;

  String cancelInput() {
    outcome = AiPhase.cancelled;
    return businessCancelled;
  }

  Future<bool> confirm(String operation, String label) async {
    onPhase?.call(AiPhase.confirmation);
    final accepted = await ui.confirm(operation, label);
    if (!accepted) outcome = AiPhase.declined;
    return accepted;
  }

  final bool allowChoice, latest;
  final List<String> preferred;
  final RecordTarget? reference;
  LibraryPath? get libraryPath => switch (reference?.key) {
    final LibraryPath path => path,
    _ => null,
  };
  VenuePath? get venuePathFilter => switch (reference?.key) {
    final VenuePath path => path,
    _ => null,
  };
  final ResourceStore? resources;
  final BridgeSessionClient client;
  final AppSessionWrites writes;
  final IhomeService? Function() ihome;
  final void Function(UiError) report;
  final AiBusinessInteraction ui;
  final BusinessCurrent current;
  final Future<AiSeatPreference?> Function()? seatPreference;
  AiBusinessFacts seatHints = const {};
  int page = 1;
  bool more = false;

  /// 路径只核对这一层已经具备的字段。最终候选仍须通过全部限定。
  Future<List<T>> paths<T>(
    String title,
    List<T> values,
    String Function(T) label, {
    AiBusinessFacts Function(T)? facts,
  }) async {
    if (!await current()) throw const AiException(businessCancelled);
    if (facts != null) {
      values = values
          .where(
            (v) => criteria.matches(
              facts(v),
              partial: true,
              delegated: allowChoice,
            ),
          )
          .toList();
      if (allowChoice) values = rankSeats(values, facts);
    }
    if (!allowChoice) return [await pick(title, values, label)];
    return values;
  }

  List<T> rankSeats<T>(List<T> values, AiBusinessFacts Function(T) facts) {
    if (values.length < 2 || (preferred.isEmpty && seatHints.isEmpty))
      return values;
    int rank(T value) {
      final fields = facts(value);
      for (final (index, term) in preferred.indexed) {
        if (fields.values.whereType<String>().any((s) => s.contains(term)))
          return preferred.length - index + 1;
      }
      return fields.entries
          .where((e) => e.value != null && e.value == seatHints[e.key])
          .length;
    }

    final ranked = values.indexed.map((e) => (rank(e.$2), e.$1, e.$2)).toList();
    ranked.sort(
      (a, b) => a.$1 == b.$1 ? a.$2.compareTo(b.$2) : b.$1.compareTo(a.$1),
    );
    return [for (final item in ranked) item.$3];
  }

  Future<T> pick<T>(
    String title,
    List<T> values,
    String Function(T) label,
  ) async {
    if (!await current()) throw const AiException(businessCancelled);
    if (values.isEmpty) throw AiException('没有可用的「$title」候选，未提交。');
    if (values.length == 1 || allowChoice) return values.first;
    final labels = values.map(label).toList();
    onPhase?.call(AiPhase.interaction);
    final index = await ui.choose(
      AiBusinessSelection(title, labels, submit: false),
    );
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

  Future<String?> records(DynamicResourceKey key) async {
    final result = await read(key);
    if (result.details.isEmpty) return null;
    return '当前记录（请比对）：${result.details.take(3).map((r) => businessLabel([r.title, r.subtitle])).join('；')}';
  }

  Future<String> submit(Future<ActionResult> Function() send) {
    onPhase?.call(AiPhase.submitting);
    return receipt(send());
  }

  Future<String> receipt(Future<ActionResult> pending) async {
    final result = await pending;
    outcome = AiPhase.failed;
    if (result.issue case final issue?) {
      if (await current()) report(issue);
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
      report(issue);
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

extension BusinessTime on BusinessJob {
  bool inTime({String? day, String? start, String? end}) {
    final date = criteria.day;
    final period = criteria.period;
    if (date != null && businessDate(day ?? start) != date) return false;
    if (period == null) return true;
    final time = businessMinute(start);
    final range = businessWindow(period);
    return range != null &&
        time != null &&
        time >= range.from &&
        time < range.to &&
        (range.end == null || businessMinute(end) == range.end);
  }
}
