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
  const AiBusinessSelection(this.operation, this.choices);
  final String operation;
  final List<String> choices;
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

typedef AiBusinessFacts = Map<AiBusinessField, String?>;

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

final class AiBusinessInteraction {
  const AiBusinessInteraction({
    required this.choose,
    required this.confirm,
    this.dismiss,
    this.reason,
    this.scan,
    this.sport,
    this.venue,
    this.hangzhou,
  });
  final Future<int?> Function(AiBusinessSelection) choose;
  final Future<bool> Function(String operation, String target) confirm;
  final void Function()? dismiss;
  final Future<String?> Function()? reason;
  final AiBusinessScan? scan;

  final Future<YgdkSubmitInput?> Function(List<FeatureDetail> items)? sport;
  final Future<CgyySubmitInput?> Function(AiVenueForm form)? venue;
  final Future<HangzhouCgyySubmitInput?> Function(AiHangzhouForm form)?
  hangzhou;
}
