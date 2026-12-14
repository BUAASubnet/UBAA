import 'package:ubaa_bindings/ubaa_bindings.dart' show BridgeAiBusiness;
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../store/resource_keys.dart';
import '../business/targets.dart' show businessLabel;
import 'intent.dart';
import 'reader.dart';

SpocAssignmentPresentation? verifiedSpocDetail(
  FeatureResult result,
  String courseId,
  String assignmentId,
) {
  final data = result.details.singleOrNull?.presentation;
  return data is SpocAssignmentPresentation &&
          data.isDetail &&
          data.courseId == courseId &&
          data.assignmentId == assignmentId
      ? data
      : null;
}

extension RecordAssignments on RecordRead {
  Future<void> assignment() async {
    final spoc = topic == AiReadTopic.spoc;
    final list = spoc
        ? await core(CoreSlotId.spocAssignments, store.spocAssignments)
        : topic == AiReadTopic.judgeAll
        ? await feature(const JudgeSummariesKey(includeExpired: true))
        : await core(CoreSlotId.judgeSummaries, store.judgeSummaries);
    if (list == null) return;
    if (list.overview case SpocTermOverview term) {
      range = term.termName ?? term.termCode;
    } else if (!spoc) {
      range = topic == AiReadTopic.judgeAll ? '含已截止作业' : '未截止作业';
    }
    ({String parent, String id, String title})? identity(FeatureDetail d) {
      final p = d.presentation;
      if (p is SpocAssignmentPresentation && spoc) {
        return (parent: p.courseId, id: p.assignmentId, title: d.title);
      }
      if (p is JudgeAssignmentPresentation && !spoc) {
        return (parent: p.courseId, id: p.assignmentId, title: d.title);
      }
      return null;
    }

    final target = selection.target;
    final hits = list.details
        .where(
          (d) => target == null
              ? matches([d.title, d.subtitle])
              : identity(d) == target,
        )
        .toList();
    if (target != null && hits.length != 1) {
      unavailable('原作业已变动，请重新查询。');
      return;
    }
    if (hits.isEmpty) return;
    if (hits.length != 1 ||
        (target == null && selection.filter.trim().isEmpty)) {
      choose = true;
      note = '可按序号或课程名继续询问作业详情。';
      for (final d in hits) {
        final identityKey = identity(d);
        if (identityKey != null) {
          selection.links[rows.length] = RecordScope(kind, target: identityKey);
          if (spoc) _assignmentTarget(identityKey);
        }
        add(d.title, d.subtitle ?? '未标明课程');
      }
      return;
    }
    await _detail(hits.single);
  }

  void _assignmentTarget(AiFileReference ref) {
    if (ref.parent.isEmpty) return;
    file(ref, [
      BridgeAiBusiness.spocSubmit,
      BridgeAiBusiness.spocAttachmentDownload,
      BridgeAiBusiness.spocSubmissionDownload,
    ]);
  }

  Future<void> _detail(FeatureDetail chosen) async {
    final spoc = topic == AiReadTopic.spoc;
    final nav = chosen.readNavigation;
    if (nav == null || nav.feature != topic.feature) {
      unavailable('这项作业未提供详情入口。');
      return;
    }
    // 只使用该条目已有的类型化导航；模型和筛选输入都不能指定 ID。
    final q = nav.query;
    final key = switch ((nav.feature, q.view, q.courseId, q.assignmentId)) {
      (FeatureId.spoc, FeatureQueryView.spocDetail, _, final String id)
          when id.isNotEmpty =>
        SpocDetailKey(id),
      (
        FeatureId.judge,
        FeatureQueryView.judgeDetail,
        final String course,
        final String id,
      )
          when id.isNotEmpty && course.isNotEmpty =>
        JudgeDetailKey(courseId: course, assignmentId: id),
      _ => null,
    };
    if (key == null) {
      unavailable('作业标识不完整。');
      return;
    }
    final detail = await feature(key);
    if (detail == null) return;
    final item = detail.details.singleOrNull;
    final data = item?.presentation;
    final summary = chosen.presentation;
    if (item != null &&
        data is SpocAssignmentPresentation &&
        spoc &&
        summary is SpocAssignmentPresentation &&
        verifiedSpocDetail(detail, summary.courseId, q.assignmentId!) != null) {
      _assignmentTarget((
        parent: data.courseId,
        id: data.assignmentId,
        title: item.title,
      ));
      add(
        item.title,
        businessLabel([
          data.statusText,
          if (data.dueTime != null) '截止 ${data.dueTime}',
          if (data.score != null) '分值 ${data.score}',
          if (data.attachment?.fileName case final name?) '附件 $name',
          if (data.submittedFile?.fileName case final name?) '已交 $name',
          if (data.submittedAt != null) '提交于 ${data.submittedAt}',
        ]),
        source: data.courseName,
      );
      _description(data.contentPlainText);
    } else if (item != null &&
        data is JudgeAssignmentPresentation &&
        !spoc &&
        data.isDetail &&
        data.courseId == q.courseId &&
        data.assignmentId == q.assignmentId) {
      add(
        item.title,
        businessLabel([
          data.statusText,
          if (data.dueTime != null) '截止 ${data.dueTime}',
          '得分 ${data.myScore ?? "未提供"} / ${data.maxScore ?? "未提供"}',
        ]),
        source: data.courseName,
      );
      _description(data.contentPlainText);
      for (final problem in data.problems) {
        add(
          problem.name,
          '${problem.statusText} · ${problem.score ?? "未提供"} / ${problem.maxScore ?? "未提供"}',
        );
      }
      if (data.problems.length < data.totalProblems) {
        partial = true;
        note = '仅显示已返回的题目，缺失分数不按零分计算。';
      }
    } else {
      unavailable('无法核实作业详情，请在作业页确认。');
    }
  }

  void _description(String? text) {
    if (text == null || text.trim().isEmpty) return;
    final chars = text.runes;
    add(
      '作业说明',
      '${String.fromCharCodes(chars.take(280))}${chars.length > 280 ? "…" : ""}',
    );
  }
}
