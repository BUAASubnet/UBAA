import 'package:ubaa_app/domain.dart';

typedef RepairWriteRunner = Future<T> Function<T>(Future<T> Function() run);

/// 随手拍页面所需的服务与本地照片能力，由宿主一起注入。
final class RepairAccess {
  const RepairAccess({required this.service, this.pickPhoto, this.runWrite});

  final RepairService service;
  final Future<PhotoAttachmentInput?> Function()? pickPhoto;
  final RepairWriteRunner? runWrite;

  RepairAccess withRunWrite(RepairWriteRunner? runWrite) =>
      RepairAccess(service: service, pickPhoto: pickPhoto, runWrite: runWrite);
}
