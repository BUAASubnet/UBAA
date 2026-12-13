import 'package:clock/clock.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeAiBusiness, BridgeAiBusinessDecision;
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/bridge_adapter.dart';
import '../controller/error_mapper.dart';
import '../session/app_session_writes.dart';
import '../store/resource_keys.dart';
import '../store/resource_store.dart';

import 'records/intent.dart';
import 'business/files.dart';
import 'business/job.dart';
import 'business/targets.dart';
import 'business/venue_ranges.dart';
import 'business/evaluation_batch.dart';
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

/// 终交或可能丧失原资格的操作，即使已委托代办也要由本人最后确认。
bool _requiresConfirmation(BridgeAiBusiness operation) => const {
  BridgeAiBusiness.evaluation,
  BridgeAiBusiness.bykcDeselect,
  BridgeAiBusiness.bookingCancel,
  BridgeAiBusiness.seatCancel,
  BridgeAiBusiness.venueCancel,
  BridgeAiBusiness.hangzhouCancel,
}.contains(operation);

/// 只在本轮办理时借用的本机数据源，不传给模型。
final class BusinessSources {
  const BusinessSources({this.resources, this.seatPreference, this.previous});
  final ResourceStore? resources;
  final Future<AiSeatPreference?> Function()? seatPreference;
  final RecordTurn? previous;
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
    return runConfirmed(
      decision,
      ui,
      prompt: prompt,
      fullAccess: fullAccess,
      current: current,
      sources: sources,
      onPhase: onPhase,
    );
  }

  /// 模型只给筛选条件，办理目标和回执由本机业务入口核实。
  Future<String> runConfirmed(
    BridgeAiBusinessDecision decision,
    AiBusinessInteraction ui, {
    required String prompt,
    bool fullAccess = false,
    required Future<bool> Function() current,
    BusinessSources sources = const BusinessSources(),
    void Function(AiPhase)? onPhase,
  }) async {
    String skipped(String reason) {
      onPhase?.call(AiPhase.skipped);
      return reason;
    }

    final plan = decision.plan;
    if ((plan.day != null || plan.period != null) &&
        !_timedOperations.contains(plan.operation))
      return skipped('该业务无法按时间核实目标，请补充名称，未提交。');
    final day = businessDate(plan.day);
    if ((plan.day != null && day == null) ||
        (plan.period != null &&
            !validBusinessPeriod(plan.period!, plan.operation))) {
      return skipped('请补充明确的日期和时段，未提交。');
    }
    final AiBusinessCriteria criteria;
    final RecordTarget? reference;
    try {
      (criteria, reference) = _resolveTargets(
        decision,
        prompt,
        day,
        sources.previous,
      );
    } on AiException catch (error) {
      return skipped(error.message);
    }
    final operation = reference?.operation ?? plan.operation;
    return _execute(
      BusinessJob(
        client,
        writes,
        ihome,
        report,
        ui,
        reference == null
            ? current
            : () async =>
                  reference!.current() &&
                  await current() &&
                  reference!.current(),
        fullAccess && !_requiresConfirmation(operation),
        reference: reference,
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
      operation,
    );
  }

  (AiBusinessCriteria, RecordTarget?) _resolveTargets(
    BridgeAiBusinessDecision decision,
    String prompt,
    String? day,
    RecordTurn? previous,
  ) {
    final plan = decision.plan;
    final fields = decision.fields?.toList();
    final terms = plan.terms.toList();
    RecordTarget? reference;
    if (fields != null && fields.length == terms.length) {
      final refs = <String, String>{};
      for (var i = fields.length - 1; i >= 0; i--) {
        if (!const {
          'previous',
          'previousRow',
          'previousCard',
        }.contains(fields[i]))
          continue;
        if (refs.containsKey(fields[i]))
          throw const AiException('请明确一个目标，未提交。');
        refs[fields.removeAt(i)] = terms.removeAt(i);
      }
      if (refs.isNotEmpty) {
        if (decision.allowChoice ||
            refs.containsKey('previous') == refs.containsKey('previousRow') ||
            fields.any((f) => f == 'batchName' || f == 'batchAll'))
          throw const AiException('请明确一项办理目标，未提交。');
        reference = previous?.takeTarget(plan.operation, prompt, refs);
        if (reference == null)
          throw const AiException('无法唯一核对上一轮卡片，请重新查询，未提交。');
      }
    }
    if (fields != null &&
        (fields.length != terms.length ||
            fields.any((s) => !TargetField.values.asNameMap().containsKey(s))))
      throw const AiException('条件字段不完整，请核对后重试，未提交。');
    final criteria = AiBusinessCriteria(
      batchRequest: fields?.contains('batchAll') == true ? prompt : null,
      fields: fields == null
          ? const []
          : List.unmodifiable(fields.map(TargetField.values.byName)),
      terms: List.unmodifiable(terms),
      reference: reference?.key is AiFileReference
          ? reference!.key as AiFileReference
          : null,
      exclude: List.unmodifiable(plan.exclude),
      day: day,
      period: plan.period,
      folder: plan.folder,
      destination: plan.destination,
      newName: plan.newName,
    );
    if (criteria.isBatch &&
        (criteria.batchAll != decision.allowChoice ||
            !validBatch(plan.operation, criteria, decision.allowChoice))) {
      throw const AiException('请明确同一项操作的完整目标和范围，未执行。');
    }
    return (criteria, reference);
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
      final ref = job.reference;
      if (ref != null &&
          (job.criteria.reference != null ||
              job.venuePathFilter != null ||
              operation == BridgeAiBusiness.scanSignin) &&
          !await ref.recheck(current))
        return businessChanged;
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
    BridgeAiBusiness.hangzhouCancel => choose(
      '取消杭州预约',
      () => orders(op),
      consequence: WriteConsequences.venueCancel,
    ),
    BridgeAiBusiness.evaluation =>
      criteria.isBatch ? evaluateBatch() : choose('提交评教', evaluation),
    BridgeAiBusiness.scanSignin => signin(),
    BridgeAiBusiness.ygdk => sport(),
    BridgeAiBusiness.seatReserve => seat(),
    BridgeAiBusiness.venueReserve => venue(false),
    BridgeAiBusiness.hangzhouReserve => venue(true),
    final operation => handoffFile(operation, this),
  };
}
