/// UBAA Flutter 客户端的平台能力边界。
library;

export 'src/platform/infrastructure/app_update_platform.dart';
export 'src/platform/infrastructure/cloud_print_file.dart';

export 'package:ubaa_app/domain.dart'
    show AgendaFileResult, UiError, UbaaErrorCode;
export 'src/platform/credentials.dart';
export 'src/platform/defaults.dart';
export 'diagnostic_operation.dart';
export 'src/platform/diagnostics.dart';
export 'src/platform/location.dart';
export 'src/platform/media.dart';
export 'src/platform/media/video_playback.dart';
export 'src/platform/web_view.dart';
export 'src/platform/paths.dart';
export 'src/platform/telemetry.dart';
export 'src/platform/ui_error.dart';
export 'src/platform/reminders.dart';
export 'src/platform/grade_scores.dart';
export 'src/platform/bykc_filters.dart';
export 'src/platform/campus_preference.dart';
export 'src/platform/infrastructure/cgyy_defaults.dart';
export 'src/platform/infrastructure/recent_features.dart';
export 'src/platform/app_information.dart';
export 'src/platform/infrastructure/appearance.dart';
export 'src/platform/secure_material.dart';
export 'src/platform/account_state.dart';
export 'src/bridge/desktop_accounts.dart' show desktopSessionCapabilities;
export 'src/platform/mail_credentials.dart';
export 'src/platform/schedule_widgets.dart';
export 'src/platform/system_calendar.dart';
export 'src/platform/system_calendar_store.dart';
export 'src/platform/infrastructure/preferences.dart';
export 'src/platform/infrastructure/network_monitor.dart';
export 'src/platform/infrastructure/place_preferences.dart';

export 'src/platform/infrastructure/agenda_file.dart';
export 'src/platform/infrastructure/gallery_image_saver.dart';
export 'src/platform/infrastructure/bhpan_file.dart';
export 'src/platform/infrastructure/bhpan_download.dart';
export 'src/platform/infrastructure/classroom_slide_staging.dart';
export 'src/platform/infrastructure/diagnostic_report.dart';
