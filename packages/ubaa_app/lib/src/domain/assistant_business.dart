import 'package:ubaa_bindings/ubaa_bindings.dart'
    show CgyyPurposeTypes, YgdkItem;

import 'common/route.dart';
import 'store/read_result.dart';
import 'write/actions.dart';
import 'write/inputs.dart';

typedef AiBusinessScan =
    Future<String?> Function(String course, Future<bool> Function() recheck);

typedef AiVenueForm = ({
  List<CgyyReserveAction> actions,
  String label,
  ConnectionMode route,
  Future<ReadResult<CgyyPurposeTypes>> Function(bool) purposes,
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
  final Future<String?> Function(String target)? reason;
  final AiBusinessScan? scan;

  final Future<YgdkSubmitInput?> Function(List<YgdkItem> items)? sport;
  final Future<CgyySubmitInput?> Function(AiVenueForm form)? venue;
  final Future<HangzhouCgyySubmitInput?> Function(AiHangzhouForm form)?
  hangzhou;
}
