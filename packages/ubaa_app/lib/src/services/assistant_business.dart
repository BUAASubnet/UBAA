import 'package:clock/clock.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeAiBusiness, BridgeAiBusinessDecision;
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/bridge_adapter.dart';
import '../controller/error_mapper.dart';
import '../session/app_session_writes.dart';
import '../store/resource_keys.dart';
import '../store/resource_store.dart';

import 'business/files.dart';
import 'business/job.dart';
import 'business/targets.dart';
import 'business/seats.dart';

part 'business/courses.dart';
part 'business/ihome.dart';
part 'business/onsite.dart';
part 'business/venues.dart';

const _timedOperations = {
  BridgeAiBusiness.bykcSelect,
  BridgeAiBusiness.bykcDeselect,
  BridgeAiBusiness.bykcSignIn,
  BridgeAiBusiness.bykcSignOut,
  BridgeAiBusiness.bookingCancel,
  BridgeAiBusiness.seatCancel,
  BridgeAiBusiness.venueCancel,
  BridgeAiBusiness.hangzhouCancel,
  BridgeAiBusiness.seatReserve,
  BridgeAiBusiness.venueReserve,
  BridgeAiBusiness.hangzhouReserve,
  BridgeAiBusiness.scanSignin,
  BridgeAiBusiness.ygdk,
  BridgeAiBusiness.loanRenew,
};

/// 只在本轮办理时借用的本机数据源，不传给模型。
final class BusinessSources {
  const BusinessSources({this.resources, this.seatPreference});
  final ResourceStore? resources;
  final Future<AiSeatPreference?> Function()? seatPreference;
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
  final _used = Expando<bool>();

  /// 普通提议与隔离核实一致后，再按本轮服务授权选择和复查候选。
  Future<String> runVerified(
    BridgeAiBusinessDecision? decision,
    AiBusinessInteraction ui, {
    required String prompt,
    required bool fullAccess,
    required Future<bool> Function() current,
    BusinessSources sources = const BusinessSources(),
    void Function(AiPhase)? onPhase,
  }) async {
    String skipped(String reason) {
      onPhase?.call(AiPhase.skipped);
      return reason;
    }

    if (decision == null || prompt.trim().isEmpty)
      return skipped('请明确要办理的操作和范围，未提交。');
    final plan = decision.plan;
    if (_used[plan] == true) return skipped('本轮提议已处理，请先核对结果。');
    _used[plan] = true;
    final fragments = [
      ...plan.terms,
      ...plan.exclude,
      ...decision.preferred,
      ?plan.period,
      ?plan.folder,
      ?plan.destination,
      ?plan.newName,
    ];
    if ((plan.day != null && !prompt.contains(plan.day!)) ||
        !coversBusinessLimits(prompt, decision) ||
        fragments.any(
          (v) =>
              v.trim().isEmpty ||
              !prompt.contains(v) ||
              v.contains(RegExp(r'[\r\n/\\]')),
        )) {
      return skipped('业务条件与本轮请求不符，未提交。');
    }
    if ((plan.day != null || plan.period != null) &&
        !_timedOperations.contains(plan.operation))
      return skipped('该业务无法按时间核实目标，请补充名称，未提交。');
    final day = businessDate(plan.day);
    if ((plan.day != null && day == null) ||
        (plan.period != null && businessWindow(plan.period!) == null)) {
      return skipped('请补充明确的日期和时段，未提交。');
    }
    final fields = decision.fields;
    if (fields != null &&
        (fields.length != plan.terms.length ||
            fields.any((s) => !TargetField.values.asNameMap().containsKey(s))))
      return skipped('条件字段不完整，请核对后重试，未提交。');
    final criteria = AiBusinessCriteria(
      fields: fields == null
          ? const []
          : List.unmodifiable(fields.map(TargetField.values.byName)),
      terms: List.unmodifiable(plan.terms),
      exclude: List.unmodifiable(plan.exclude),
      day: day,
      period: plan.period,
      folder: plan.folder,
      destination: plan.destination,
      newName: plan.newName,
    );
    return _execute(
      BusinessJob(
        client,
        writes,
        ihome,
        report,
        ui,
        current,
        fullAccess,
        criteria: criteria,
        onPhase: onPhase,
        resources: sources.resources,
        seatPreference: sources.seatPreference,
        allowChoice:
            decision.allowChoice &&
            const {
              BridgeAiBusiness.bykcSelect,
              BridgeAiBusiness.seatReserve,
              BridgeAiBusiness.venueReserve,
              BridgeAiBusiness.hangzhouReserve,
            }.contains(plan.operation),
        preferred: List.unmodifiable(decision.preferred),
        latest: decision.latest ?? false,
      ),
      plan.operation,
    );
  }

  Future<String> _execute(BusinessJob job, BridgeAiBusiness operation) async {
    final current = job.current;
    if (_busy) {
      job.onPhase?.call(AiPhase.skipped);
      return '上一笔仍在办理，请先核对结果。';
    }
    _busy = true;
    try {
      if (!await current()) return businessCancelled;
      return await job.run(operation);
    } on AiException catch (error) {
      return error.message;
    } on Object catch (error) {
      final issue = UbaaErrorMapper.fromObject(error);
      if (await current()) report(issue);
      return '未提交。${issue.message}';
    } finally {
      _busy = false;
      if (await current()) job.onPhase?.call(job.outcome);
    }
  }
}

extension on BusinessJob {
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
    BridgeAiBusiness.bookingCancel => choose(
      '取消预约',
      allOrders,
      consequence: WriteConsequences.venueCancel,
    ),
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
    final operation => handoffFile(operation, this),
  };
}
