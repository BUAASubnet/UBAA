import 'package:ubaa_domain/ubaa_domain.dart';

/// 云打印页面所需的服务与本地文件能力，由宿主一起注入。
final class CloudPrintAccess {
  const CloudPrintAccess({
    required this.service,
    this.pickFiles,
    this.pickFolder,
    this.previewPdf,
    this.renderPdf,
  });

  final CloudPrintService service;
  final Future<List<PrintSource>> Function()? pickFiles;
  final Future<PrintDownloadFolder?> Function(bool Function())? pickFolder;
  final PrintPdfPreview? previewPdf;
  final PrintPdfRenderer? renderPdf;
}
