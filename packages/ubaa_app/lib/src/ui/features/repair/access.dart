import 'package:ubaa_app/domain.dart';

/// 随手拍页面所需的服务与本地照片能力，由宿主一起注入。
final class RepairAccess {
  const RepairAccess({required this.service, this.pickPhoto});

  final RepairService service;
  final Future<PhotoAttachmentInput?> Function()? pickPhoto;
}
