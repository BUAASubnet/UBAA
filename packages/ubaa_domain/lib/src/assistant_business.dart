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

typedef AiBusinessLocation = ({double lat, double lng});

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
  final List<String> terms, exclude;
  final List<AiBusinessField> fields;
  final String? day, period, folder, destination, newName;

  bool get batchAll => fields.contains(AiBusinessField.batchAll);
  bool get isBatch => batchAll || fields.contains(AiBusinessField.batchName);
  List<String> get batchNames => [
    for (final (i, f) in fields.indexed)
      if (f == AiBusinessField.batchName) terms[i],
  ];

  /// 只有批量专用入口能消费并列目标，其他条件仍逐项同时满足。
  List<T> batchTargets<T>(
    Iterable<T> candidates,
    AiBusinessFacts Function(T) facts,
  ) {
    if (!isBatch || fields.length != terms.length) return [];
    final filtered = <T>[];
    for (final item in candidates) {
      final values = facts(item);
      if (!coversBatchNames(values)) {
        return [];
      }
      if (matches(values, batch: true)) filtered.add(item);
    }
    if (batchAll) return filtered;
    final selected = <T>[];
    for (final name in batchNames) {
      final item = filtered
          .where((e) => facts(e)[AiBusinessField.name] == name)
          .singleOrNull;
      if (item == null) return [];
      selected.add(item);
    }
    return selected;
  }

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
          !exclude.contains(value) &&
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
    if (exclude.any((v) => values.any((text) => text.contains(v))))
      return false;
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

typedef AiBusinessFiles =
    Future<String> Function(
      AiFileKind kind,
      Future<bool> Function() current, {
      AiBusinessCriteria? criteria,
    });

final class AiBusinessInteraction {
  const AiBusinessInteraction({
    required this.choose,
    required this.confirm,
    this.dismiss,
    this.location,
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
  final Future<AiBusinessLocation?> Function()? location;
  final Future<String?> Function()? reason;
  final AiBusinessScan? scan;
  final AiBusinessFiles? files;
  final Future<YgdkSubmitInput?> Function(List<FeatureDetail> items)? sport;
  final Future<CgyySubmitInput?> Function(AiVenueForm form)? venue;
  final Future<HangzhouCgyySubmitInput?> Function(AiHangzhouForm form)?
  hangzhou;
}
