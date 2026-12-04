/// UBAA 客户端应用协调层。
library;

export 'src/backend.dart';
export 'src/services/classroom_slide_export.dart';
export 'src/services/spoc_files.dart';
export 'src/services/ygdk_reminders.dart';
export 'src/services/cgyy_defaults.dart';
export 'src/presentation/course_hub.dart';
export 'src/controller/course_hub.dart';
export 'src/presentation/schedule_widget.dart';
export 'src/controller/schedule_widget_publisher.dart';
export 'src/bridge_backend.dart';
export 'src/app_controller.dart';
export 'src/write_controller.dart';
export 'src/controller/grade_score_watch.dart';
export 'src/controller/read_scheduler.dart'
    show
        ReadSchedulerTrace,
        ReadSchedulerTraceKind,
        ReadPriority,
        ReadLane,
        ReadOperation;

export 'src/contracts/app_service.dart';
