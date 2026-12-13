import 'common/route.dart';
import 'feature/result.dart';
import 'write/actions.dart';
import 'write/inputs.dart';
import 'write/models.dart';

/// 只存在本轮的设备接力。扫码内容不离开宿主，提交前回调重新核实账号和课程。
typedef AiBusinessScan =
    Future<ActionResult?> Function(
      String course,
      Future<bool> Function() recheck,
    );

typedef AiVenueForm = ({
  List<CgyyReserveAction> actions,
  String label,
  ConnectionMode route,
  Future<FeatureResult> Function(bool) purposes,
});
typedef AiHangzhouForm = ({
  List<CgyyReserveAction> actions,
  String label,
  Future<HangzhouCgyyCaptcha> Function() captcha,
});

/// 只在本机显示本次在线候选；返回的序号只对这一次选择有效。
final class AiBusinessSelection {
  const AiBusinessSelection(
    this.operation,
    this.choices, {
    required this.submit,
    this.page = 1,
    this.hasMore = false,
  });
  static const nextPage = -1, previousPage = -2;
  final int page;
  final bool hasMore;
  final String operation;
  final List<String> choices;
  final bool submit;
}

/// 候选、文件和提交参数留在本机。
enum AiFileKind {
  courseDownload('下载课件'),
  classroomPptExport('导出课堂 PPT'),
  spocSubmit('提交 SPOC 文件作业'),
  spocAttachmentDownload('下载作业附件'),
  spocSubmissionDownload('下载我的作业提交文件'),
  bhpanDownload('下载云盘文件'),
  bhpanPreview('预览云盘文件'),
  bhpanUpload('上传到云盘'),
  bhpanCreateFolder('新建云盘文件夹'),
  bhpanRename('重命名云盘文件'),
  bhpanMove('移动云盘文件'),
  bhpanCopy('复制云盘文件'),
  bhpanRecycle('移入云盘回收站'),
  bhpanRestore('恢复云盘文件'),
  bhpanDeleteForever('永久删除云盘文件'),
  bhpanCreateShare('创建云盘分享'),
  bhpanUpdateShare('修改云盘分享'),
  bhpanCancelShare('取消云盘分享'),
  bhpanSaveReceived('转存收到的分享'),
  bhpanCopyLink('复制云盘分享链接'),
  bhpanDownloadReceived('下载收到的分享'),
  printUpload('上传到待打印'),
  scanSave('保存扫描件'),
  printPreview('预览待打印文档'),
  scanPreview('预览扫描件'),
  printDelete('删除待打印任务'),
  scanDelete('删除扫描件');

  const AiFileKind(this.label);
  final String label;
}

/// 区分业务对象本身、编号与附加条件。展示拼接文本不得作为匹配依据。
enum AiBusinessField {
  name,
  number,
  course,
  author,
  teacher,
  category,
  campus,
  library,
  floor,
  area,
  venue,
  space,
  seat,
  location,
  topic,
  assignment,
  batchName,
  batchAll,
}

typedef AiFileReference = ({String parent, String id, String title});

typedef AiBusinessFacts = Map<AiBusinessField, String?>;

/// 仅限本轮已绑定的本机选座偏好。未明确的字段为空，不传递记忆正文。
typedef AiSeatPreference = ({
  String? library,
  String? floor,
  String? area,
  String? name,
  String? seat,
});

/// 仅包含经过本轮原话核验的限制。文件句柄和实际写入对象由在线业务列表提供。
final class AiBusinessCriteria {
  const AiBusinessCriteria({
    this.terms = const [],
    this.fields = const [],
    this.exclude = const [],
    this.day,
    this.period,
    this.folder,
    this.destination,
    this.newName,
    this.reference,
    this.batchRequest,
  });
  final AiFileReference? reference;

  /// 仅本机比对全体委托中被遗漏的真实名称，不写入历史或回传工具。
  final String? batchRequest;
  final List<String> terms;

  /// 仅含经过原文核验的目标值，如“高数”，不含“除了”等限定词。
  final List<String> exclude;
  final List<AiBusinessField> fields;
  final String? day, period, folder, destination, newName;

  bool get batchAll => fields.contains(AiBusinessField.batchAll);
  bool get isBatch => batchAll || fields.contains(AiBusinessField.batchName);
  List<String> get batchNames => [
    for (final (i, f) in fields.indexed)
      if (f == AiBusinessField.batchName) terms[i],
  ];

  /// 点名可以指作业标题或文件名。两者命中不同条目时不能猜测用户所指。
  List<T> batchTargets<T>(
    Iterable<T> candidates,
    AiBusinessFacts Function(T) facts,
  ) {
    if (!isBatch ||
        fields.length != terms.length ||
        reference != null ||
        fields.contains(AiBusinessField.name))
      return [];
    final names = batchNames;
    if (batchAll) {
      final i = fields.indexOf(AiBusinessField.batchAll);
      if (names.isNotEmpty ||
          fields.lastIndexOf(AiBusinessField.batchAll) != i ||
          RegExp('[0-9零〇一二两三四五六七八九十百]').hasMatch(terms[i]))
        return [];
    } else if (names.length < 2 || names.toSet().length != names.length) {
      return [];
    }
    final filtered = <T>[];
    final missing = exclude.toSet();
    final seen = <String>{};
    final assignments = <String>{};
    for (final item in candidates) {
      final values = facts(item);
      if (!coversBatchNames(values)) return [];
      if (batchAll) {
        for (final text in values.values.whereType<String>()) {
          missing.removeWhere(text.contains);
        }
      }
      if (!matches(values, batch: true)) continue;
      if (batchAll) {
        final name = values[AiBusinessField.name];
        if (name == null || name.trim().isEmpty || !seen.add(name)) return [];
        final assignment = values[AiBusinessField.assignment];
        if (assignment != null && !assignments.add(assignment)) return [];
      }
      filtered.add(item);
    }
    if (batchAll) return missing.isEmpty ? filtered : [];
    final selected = <T>[];
    var byFile = true, byAssignment = true;
    for (final name in names) {
      final item = filtered.where((e) {
        final values = facts(e);
        return values[AiBusinessField.name] == name ||
            values[AiBusinessField.assignment] == name;
      }).singleOrNull;
      if (item == null || selected.contains(item)) return [];
      // 整组必须能用同一种名称解释，不能拿另一份作业的同名文件补缺。
      final values = facts(item);
      byFile = byFile && values[AiBusinessField.name] == name;
      byAssignment = byAssignment && values[AiBusinessField.assignment] == name;
      if (!byFile && !byAssignment) return [];
      selected.add(item);
    }
    return selected;
  }

  bool _excluded(String text) => exclude.any(text.contains);

  /// 名称即使因已办或不具备资格被筛掉，也不能改为办理其他目标。
  bool coversBatchNames(AiBusinessFacts facts) {
    final index = fields.indexOf(AiBusinessField.batchAll);
    if (index < 0) return true;
    if (index >= terms.length) return false;
    final quantifier = terms[index];
    for (final value in facts.values.whereType<String>()) {
      if (value.isEmpty) continue;
      if (quantifier.contains(value)) return false;
      if (batchRequest?.contains(value) == true &&
          !terms.contains(value) &&
          !_excluded(value) &&
          value != folder &&
          value != destination)
        return false;
    }
    return true;
  }

  bool matches(
    AiBusinessFacts facts, {
    bool partial = false,
    bool delegated = false,
    bool batch = false,
  }) {
    if (fields.isNotEmpty && fields.length != terms.length) return false;
    final values = facts.values.whereType<String>();
    if (values.any(_excluded)) return false;
    for (final (i, term) in terms.indexed) {
      final field = fields.isEmpty ? AiBusinessField.name : fields[i];
      if (term.trim().isEmpty) return false;
      if (field == AiBusinessField.batchName ||
          field == AiBusinessField.batchAll) {
        if (!batch) return false;
        continue;
      }
      if (field == AiBusinessField.topic) {
        if (!delegated ||
            ![
              facts[AiBusinessField.name],
              facts[AiBusinessField.category],
            ].whereType<String>().any((s) => s.contains(term)))
          return false;
      } else if ((!partial || facts.containsKey(field)) &&
          facts[field] != term) {
        return false;
      }
    }
    return true;
  }
}

/// 全体办理不能把局部列表当作完整清单，分页标记与实收条数都要吻合。
extension AiBusinessPage on FeatureResult {
  bool get completeBusinessList {
    final p = pagination;
    return p == null ||
        p.page == 1 &&
            p.hasMore != true &&
            p.effectiveTotalPages <= 1 &&
            p.total == details.length;
  }
}

enum AiFileOutcome {
  completed,
  handoff,
  partial,
  cancelled,
  failed,
  unknown,
  skipped,
}

typedef AiFileResult = ({String summary, AiFileOutcome outcome});

typedef AiBusinessFiles =
    Future<AiFileResult> Function(
      AiFileKind kind,
      Future<bool> Function() current, {
      AiBusinessCriteria? criteria,
    });

final class AiBusinessInteraction {
  const AiBusinessInteraction({
    required this.choose,
    required this.confirm,
    this.dismiss,
    this.reason,
    this.scan,
    this.files,
    this.sport,
    this.venue,
    this.hangzhou,
  });
  final Future<int?> Function(AiBusinessSelection) choose;
  final Future<bool> Function(String operation, String target) confirm;
  final void Function()? dismiss;
  final Future<String?> Function()? reason;
  final AiBusinessScan? scan;
  final AiBusinessFiles? files;
  final Future<YgdkSubmitInput?> Function(List<FeatureDetail> items)? sport;
  final Future<CgyySubmitInput?> Function(AiVenueForm form)? venue;
  final Future<HangzhouCgyySubmitInput?> Function(AiHangzhouForm form)?
  hangzhou;
}
