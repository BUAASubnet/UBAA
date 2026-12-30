import 'school.dart';
import 'models.dart';

/// Core 展开的日期范围快照，不包含完整重复系列。
final class AgendaExportResult {
  const AgendaExportResult({
    required this.ics,
    required this.exportedCount,
    required this.skippedUnknownTimeCount,
  });
  final String ics;
  final int exportedCount;
  final int skippedUnknownTimeCount;
}

/// 系统文件对话框取消与保存完成分别返回，不暴露选择的本机路径。
enum AgendaFileResult { saved, cancelled, superseded, savedBeforeScopeChange }

typedef AgendaSaveFile =
    Future<AgendaFileResult> Function(
      AgendaExportResult result,
      String name,
      bool Function() isCurrent,
    );

abstract interface class AgendaExportBackend {
  Future<AgendaExportResult> exportIcs(
    AgendaQuery query,
    bool includeCompleted, {
    bool deadlinesAsEvents = false,
  });
}

abstract interface class AgendaDraftBackend {
  Future<String?> editDraft(
    String id,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaDraft draft,
    AgendaTime now,
  );
}
