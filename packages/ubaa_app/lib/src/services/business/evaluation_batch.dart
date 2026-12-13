import 'package:ubaa_bindings/ubaa_bindings.dart' show BridgeAiBusiness;
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../controller/error_mapper.dart';
import 'job.dart';
import 'targets.dart';

bool validBatch(
  BridgeAiBusiness operation,
  AiBusinessCriteria criteria,
  bool delegated,
) {
  if (criteria.reference != null) return false;
  if (!const {
    BridgeAiBusiness.evaluation,
    BridgeAiBusiness.bhpanDownload,
    BridgeAiBusiness.bhpanDownloadReceived,
    BridgeAiBusiness.bhpanMove,
    BridgeAiBusiness.bhpanCopy,
    BridgeAiBusiness.spocAttachmentDownload,
    BridgeAiBusiness.spocSubmissionDownload,
  }.contains(operation))
    return false;
  final names = criteria.batchNames;
  final all = criteria.fields.where((f) => f == TargetField.batchAll).length;
  if (all != 0)
    return all == 1 &&
        names.isEmpty &&
        delegated &&
        !criteria.fields.contains(TargetField.name);
  return names.length >= 2 &&
      names.toSet().length == names.length &&
      !criteria.fields.contains(TargetField.name);
}

extension BusinessEvaluationBatch on BusinessJob {
  Future<String> evaluateBatch() async {
    final choices = criteria.batchTargets(
      await evaluation(),
      (item) => item.facts,
    );
    if (choices.isEmpty ||
        choices.map((c) => c.key).toSet().length != choices.length ||
        choices.map((c) => c.label).toSet().length != choices.length) {
      return '待评课程不完整、同名或没有符合条件的目标，未提交。';
    }
    final titles = choices.map((c) => c.label).join('\n');
    if (!await current()) return businessCancelled;
    if (!await confirm('提交 ${choices.length} 门评教', titles)) {
      return '已取消，未提交任何评教。';
    }
    final status = <String>[];
    var applied = false;
    var failed = false;
    String? unknown;
    var stopped = false;
    for (final item in choices) {
      if (stopped || !await current()) {
        stopped = true;
        status.add('未执行');
        continue;
      }
      final fresh = await _refreshCourse(item);
      if (fresh == null || !await current()) {
        status.add('未执行（目标、资格或授权已变化）');
        stopped = true;
        continue;
      }
      // 每次只交给正式评教入口一门，下一门不能沿用本次权限和候选。
      outcome = AiPhase.skipped;
      final receipt = await commit(
        () => fresh.send(null),
        verify: fresh.verify,
      );
      if (outcome == AiPhase.applied) {
        applied = true;
        status.add('已完成');
      } else if (outcome == AiPhase.failed) {
        failed = true;
        status.add('失败');
      } else {
        stopped = true;
        if (outcome == AiPhase.unknown) unknown = receipt;
        status.add(outcome == AiPhase.unknown ? '结果未确认' : '未执行');
      }
    }
    if (!await current())
      return unknown == null ? businessCancelled : businessUnknown;
    if (unknown != null) {
      outcome = AiPhase.unknown;
    } else if (failed || stopped) {
      outcome = applied ? AiPhase.partial : AiPhase.failed;
    } else if (applied) {
      outcome = AiPhase.applied;
    } else {
      outcome = AiPhase.declined;
    }
    return [
      for (final (i, item) in choices.indexed)
        '第 ${i + 1} 门 ${item.facts[TargetField.name]}：${status[i]}',
      ?unknown,
    ].join('\n');
  }

  Future<BusinessChoice?> _refreshCourse(BusinessChoice expected) async {
    try {
      final rows = await evaluation();
      final now = rows.where((c) => c.key == expected.key).singleOrNull;
      if (now == null ||
          now.label != expected.label ||
          now.facts[TargetField.number] != expected.facts[TargetField.number] ||
          !criteria.matches(now.facts, batch: true))
        return null;
      // 之前提交的课程可能已从待评列表移除，只重核这一门，不扩大初始名单。
      final name = now.facts[TargetField.name];
      final matching = rows.where(
        (c) =>
            criteria.matches(c.facts, batch: true) &&
            (criteria.batchAll
                ? c.label == now.label
                : c.facts[TargetField.name] == name),
      );
      return matching.singleOrNull;
    } on Object catch (error) {
      if (error is! AiException && await current())
        report(UbaaErrorMapper.fromObject(error));
      return null;
    }
  }
}
