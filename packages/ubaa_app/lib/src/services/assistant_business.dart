import '../bridge/bridge_adapter.dart';
import '../session/app_session_writes.dart';

final class AssistantBusiness {
  AssistantBusiness(this.client, this.writes);
  final BridgeSessionClient client;
  final AppSessionWrites writes;
}
