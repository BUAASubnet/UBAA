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
  CgyyReserveAction action,
  String label,
  ConnectionMode route,
  Future<FeatureResult> Function(bool) purposes,
});
typedef AiHangzhouForm = ({
  CgyyReserveAction action,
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
}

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
  });
  final List<String> terms, exclude;
  final List<AiBusinessField> fields;
  final String? day, period, folder, destination, newName;

  bool matches(
    AiBusinessFacts facts, {
    bool partial = false,
    bool delegated = false,
  }) {
    if (fields.isNotEmpty && fields.length != terms.length) return false;
    final values = facts.values.whereType<String>();
    if (exclude.any((v) => values.any((text) => text.contains(v))))
      return false;
    for (final (i, term) in terms.indexed) {
      final field = fields.isEmpty ? AiBusinessField.name : fields[i];
      if (term.trim().isEmpty) return false;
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
