import '../store/resource_keys.dart';
import 'assistant_types.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/bridge_adapter.dart';
import '../session/app_session_writes.dart';
import 'business/job.dart';
import 'business/targets.dart';
part 'business/courses.dart';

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
}
