/// UBAA 跨平台共享界面组件。
library;

export 'src/features/bhpan/view.dart'
    show BhpanView, BhpanAccess, BhpanBackHandle;
export 'src/features/bhpan/write_flow.dart'
    show BhpanWriteStyle, BhpanWriteRunner;

export 'src/features/cloud_print/access.dart';
export 'src/theme.dart';
export 'src/features/assistant/controls.dart' show AssistantControls;
export 'src/features/assistant/entry.dart' show AssistantEntry;
export 'src/features/assistant/files.dart' show AiFileAccess;
export 'src/shared/feedback.dart';
export 'src/write_callbacks.dart';
export 'src/features/course_hub/pages.dart';
export 'src/features/coursework/spoc_classroom_access.dart';
export 'src/features/coursework/spoc_files_access.dart';
export 'src/features/coursework/assignment_access.dart';
export 'src/features/schedule/access.dart';
export 'src/features/libbook/access.dart';
export 'src/features/ygdk/access.dart';
export 'src/features/cgyy/access.dart';
export 'src/features/exam/access.dart';
export 'src/features/grades/access.dart';
export 'src/features/evaluation/access.dart';
export 'src/features/signin/access.dart';
export 'src/features/coursework/course_files_view.dart'
    show CourseFilesView, uiCourseFileIcon, uiFileSize;
export 'src/widgets.dart';
export 'src/app/account/account_scope.dart';
export 'src/shared/feature_catalog.dart' show UiDestination;

export 'src/shared/place_memory.dart' show UiPlaceKeys;
