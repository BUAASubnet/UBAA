import 'package:ubaa_bindings/ubaa_bindings.dart' show BridgeAiBusiness;
import 'package:ubaa_domain/ubaa_domain.dart';

import 'job.dart';

/// 只把明确列出的文件操作交给宿主，不接受字符串命令或模型提供的参数。
const _files = {
  BridgeAiBusiness.courseDownload: AiFileKind.courseDownload,
  BridgeAiBusiness.classroomPptExport: AiFileKind.classroomPptExport,
  BridgeAiBusiness.spocSubmit: AiFileKind.spocSubmit,
  BridgeAiBusiness.spocAttachmentDownload: AiFileKind.spocAttachmentDownload,
  BridgeAiBusiness.spocSubmissionDownload: AiFileKind.spocSubmissionDownload,
  BridgeAiBusiness.bhpanDownload: AiFileKind.bhpanDownload,
  BridgeAiBusiness.bhpanPreview: AiFileKind.bhpanPreview,
  BridgeAiBusiness.bhpanUpload: AiFileKind.bhpanUpload,
  BridgeAiBusiness.bhpanCreateFolder: AiFileKind.bhpanCreateFolder,
  BridgeAiBusiness.bhpanRename: AiFileKind.bhpanRename,
  BridgeAiBusiness.bhpanMove: AiFileKind.bhpanMove,
  BridgeAiBusiness.bhpanCopy: AiFileKind.bhpanCopy,
  BridgeAiBusiness.bhpanRecycle: AiFileKind.bhpanRecycle,
  BridgeAiBusiness.bhpanRestore: AiFileKind.bhpanRestore,
  BridgeAiBusiness.bhpanDeleteForever: AiFileKind.bhpanDeleteForever,
  BridgeAiBusiness.bhpanCreateShare: AiFileKind.bhpanCreateShare,
  BridgeAiBusiness.bhpanUpdateShare: AiFileKind.bhpanUpdateShare,
  BridgeAiBusiness.bhpanCancelShare: AiFileKind.bhpanCancelShare,
  BridgeAiBusiness.bhpanSaveReceived: AiFileKind.bhpanSaveReceived,
  BridgeAiBusiness.bhpanCopyLink: AiFileKind.bhpanCopyLink,
  BridgeAiBusiness.bhpanDownloadReceived: AiFileKind.bhpanDownloadReceived,
  BridgeAiBusiness.printUpload: AiFileKind.printUpload,
  BridgeAiBusiness.scanSave: AiFileKind.scanSave,
  BridgeAiBusiness.printPreview: AiFileKind.printPreview,
  BridgeAiBusiness.scanPreview: AiFileKind.scanPreview,
  BridgeAiBusiness.printDelete: AiFileKind.printDelete,
  BridgeAiBusiness.scanDelete: AiFileKind.scanDelete,
};

/// 属于文件交接的业务操作：办理详情（文件名、路径、链接等）仅在本机展示，不作为摘要回传模型。
bool isFileBusinessOperation(BridgeAiBusiness operation) =>
    _files.containsKey(operation);

Future<String> handoffFile(BridgeAiBusiness operation, BusinessJob job) async {
  final kind = _files[operation];
  final handoff = job.ui.files;
  if (kind == null || handoff == null) return '当前设备不支持这项办理，未执行。';
  job.onPhase?.call(AiPhase.interaction);
  final result = await handoff(kind, job.current, criteria: job.criteria);
  job.outcome = switch (result.outcome) {
    AiFileOutcome.completed => AiPhase.applied,
    AiFileOutcome.partial => AiPhase.partial,
    AiFileOutcome.handoff => AiPhase.handoff,
    AiFileOutcome.cancelled => AiPhase.cancelled,
    AiFileOutcome.failed => AiPhase.failed,
    AiFileOutcome.unknown => AiPhase.unknown,
    AiFileOutcome.skipped => AiPhase.skipped,
  };
  return result.summary;
}
