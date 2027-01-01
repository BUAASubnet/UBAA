/// UBAA 跨平台共享界面组件。
library;

export 'src/ui/features/bhpan/view.dart'
    show BhpanView, BhpanAccess, BhpanBackHandle;
export 'src/ui/features/bhpan/write_flow.dart'
    show BhpanWriteStyle, BhpanWriteRunner;

export 'src/ui/features/cloud_print/access.dart';
export 'src/ui/features/cloud_sync/page.dart' show CloudSyncPage;
export 'src/ui/features/cloud_sync/scope.dart' show CloudSyncScope;
export 'src/ui/features/mail/access.dart';
export 'src/ui/features/mail/alias_dialog.dart';
export 'src/ui/features/mail/compose_page.dart';
export 'src/ui/features/mail/detail_page.dart';
export 'src/ui/features/mail/inbox_page.dart';
export 'src/ui/features/mail/setup_page.dart';
export 'src/ui/features/mail/view.dart';
export 'src/ui/features/mail/webview_auth_page.dart';
export 'src/ui/features/repair/access.dart';
export 'src/ui/theme.dart';
export 'src/ui/features/assistant/controls.dart' show AssistantControls;
export 'src/ui/features/assistant/entry.dart' show AssistantEntry;
export 'src/ui/shared/feedback.dart';
export 'src/ui/features/bykc/supplement.dart'
    show BykcCourseImageLoader, BykcCourseImageSaver;
export 'src/ui/write_callbacks.dart';
export 'src/ui/features/course_hub/pages.dart';
export 'src/ui/features/coursework/spoc_classroom_access.dart';
export 'src/ui/features/coursework/spoc_files_access.dart';
export 'src/ui/features/coursework/course_files_view.dart' show CourseFilesView;
export 'src/ui/widgets.dart';
export 'src/ui/app/account/account_scope.dart';
export 'src/ui/shared/feature_catalog.dart' show UiDestination;

export 'src/ui/shared/place_memory.dart' show UiPlaceKeys;
export 'src/ui/settings/notifications_page.dart' show NotificationsSettingsPage;
