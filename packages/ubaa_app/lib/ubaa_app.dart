/// UBAA 客户端应用协调层（v2 轻量原生状态架构）。
library;

export 'src/bridge/bridge_adapter.dart';
export 'src/bridge/bridge_exceptions.dart';
export 'src/bridge/contract_version.dart';
export 'src/bridge/desktop_accounts.dart';
export 'src/bridge/live_bridge_adapter.dart';
export 'src/contracts/app_service.dart';
export 'src/controller/error_mapper.dart';
export 'src/controller/diagnostic_calls.dart';
export 'src/presentation/course_hub.dart';
export 'src/presentation/grades.dart';
export 'src/presentation/schedule_widget.dart';
export 'src/services/cgyy_defaults.dart';
export 'src/services/grade_terms.dart' show loadUndergraduateGradeTerms;
export 'src/services/classroom_slide_export.dart';
export 'src/services/spoc_files.dart';
export 'src/services/ygdk_reminders.dart';
export 'src/session/account_scope_state.dart';
export 'src/session/account_lifecycle.dart' show captureNativeAccount;
export 'src/session/app_session.dart';
export 'src/store/computed_listenable.dart';
export 'src/store/course_hub_store.dart' show CourseHubResourceStore;
export 'src/store/resource_keys.dart';
export 'src/store/resource_slot.dart';
export 'src/store/resource_store.dart';
export 'src/write/cgyy_validation.dart';
export 'src/write/ygdk_validation.dart';
