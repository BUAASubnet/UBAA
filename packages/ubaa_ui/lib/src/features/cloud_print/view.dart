import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../common/chip_strip.dart' show UiChipStrip;
import '../../common/error_card.dart' show uiErrorDetailsAction;
import '../../shared/refresh.dart' show PullToRefresh, RefreshViewport;
import '../../common/state_panel.dart' show UiStatePanel;
import '../../shared/create_button.dart';
import '../../shared/feedback.dart';
import '../../shared/loading.dart' show LoadingPlaceholder;
import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import '../../shared/file_list/file_action_sheet.dart';
import '../../shared/file_list/file_tile.dart';
import '../../shared/file_list/selection_bar.dart';
import '../../shared/when.dart' show uiCampusNow;
import '../../theme.dart';
import 'access.dart';

part 'documents.dart';
part 'document_entries.dart';
part 'document_preview.dart';
part 'records.dart';
part 'upload.dart';

enum _Section {
  queue('待打印'),
  scans('扫描文档'),
  stations('打印点'),
  records('使用记录'),
  help('帮助');

  const _Section(this.label);
  final String label;
}

class CloudPrintView extends StatefulWidget {
  const CloudPrintView({
    super.key,
    required this.access,
    this.connecting = false,
  });

  final CloudPrintAccess? access;
  final bool connecting;

  @override
  State<CloudPrintView> createState() => _CloudPrintViewState();
}

class _CloudPrintViewState extends State<CloudPrintView> {
  _Section _section = _Section.queue;
  bool _busy = false;

  @override
  void didUpdateWidget(covariant CloudPrintView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.access, widget.access) || widget.access == null) {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final access = widget.access;
    if (access == null) {
      return widget.connecting
          ? const LoadingPlaceholder()
          : const Center(child: Text('请登录学校账号后使用图书馆云打印'));
    }
    final service = access.service;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: UbaaTheme.pageInsets(context, top: 8, bottom: 4),
          child: Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final section in _Section.values)
                ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  label: Text(section.label),
                  selected: _section == section,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() => _section = section),
                ),
            ],
          ),
        ),
        Expanded(
          child: switch (_section) {
            _Section.queue || _Section.scans => _Documents(
              key: ValueKey(_section),
              service: service,
              scans: _section == _Section.scans,
              pickFiles: access.pickFiles,
              pickFolder: access.pickFolder,
              previewPdf: access.previewPdf,
              renderPdf: access.renderPdf,
              onBusy: (value) {
                if (mounted &&
                    identical(widget.access, access) &&
                    _busy != value) {
                  setState(() => _busy = value);
                }
              },
            ),
            _Section.stations => _Stations(service: service),
            _Section.records => _Records(service: service),
            _Section.help => const _Help(),
          },
        ),
      ],
    );
  }
}

class _Load<T> extends StatelessWidget {
  const _Load({required this.read, required this.retry, required this.body});
  final Future<T> read;
  final VoidCallback retry;
  final Widget Function(T) body;

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
    future: read,
    builder: (context, snapshot) {
      final Widget child;
      if (snapshot.connectionState != ConnectionState.done) {
        child = const KeyedSubtree(
          key: ValueKey('cloud-print-loading'),
          child: LoadingPlaceholder(),
        );
      } else if (snapshot.hasError) {
        final error = _asUiError(snapshot.error);
        child = Center(
          key: const ValueKey('cloud-print-error'),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_error(snapshot.error), textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(onPressed: retry, child: const Text('重试')),
                    if (uiErrorDetailsAction(context, error)
                        case final details?)
                      TextButton(onPressed: details, child: const Text('错误详情')),
                  ],
                ),
              ],
            ),
          ),
        );
      } else {
        child = KeyedSubtree(
          key: const ValueKey('cloud-print-ready'),
          child: body(snapshot.data as T),
        );
      }
      return AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        layoutBuilder: (currentChild, previousChildren) => Stack(
          alignment: Alignment.topCenter,
          fit: StackFit.passthrough,
          children: [...previousChildren, ?currentChild],
        ),
        child: child,
      );
    },
  );
}

String _error(Object? error) =>
    error is UiError ? error.message : '操作未完成，请稍后重试';

UiError? _asUiError(Object? error) => error is UiError ? error : null;

void _showError(BuildContext context, Object error) => UbaaFeedback.show(
  context,
  _error(error),
  error: _asUiError(error),
  kind: UbaaFeedbackKind.error,
);

final _printDatePattern = RegExp(r'^(\d{4})(\d{2})(\d{2})$');
final _printTimePattern = RegExp(r'^(\d{2})(\d{2})(\d{2})$');

String _dateTime(String date, String time) {
  final d = _printDatePattern.firstMatch(date);
  final t = _printTimePattern.firstMatch(time.padLeft(6, '0'));
  final day = d == null ? date : '${d[1]}-${d[2]}-${d[3]}';
  return t == null ? '$day $time' : '$day ${t[1]}:${t[2]}';
}

String _bytes(int n) => n >= 1024 * 1024
    ? '${(n / (1024 * 1024)).toStringAsFixed(1)} MiB'
    : n >= 1024
    ? '${(n / 1024).toStringAsFixed(1)} KiB'
    : '$n B';

class _Help extends StatelessWidget {
  const _Help();

  @override
  Widget build(BuildContext context) => ListView(
    padding: UbaaTheme.pageInsets(context),
    children: const [
      ListTile(
        leading: Icon(Icons.upload_file_outlined),
        title: Text('上传与打印'),
        subtitle: Text('多选本机文件并设置打印选项。上传成功后，在待打印中核对文档和页数，再到图书馆自助设备登录取件。'),
      ),
      ListTile(
        leading: Icon(Icons.insert_drive_file_outlined),
        title: Text('文件格式'),
        subtitle: Text(
          'PDF、JPG、PNG、DOCX、XLSX、PPTX 已实测可提交。官网也列有其他格式，是否能转换以服务器结果为准；遇到排版问题时建议转为 PDF。',
        ),
      ),
      ListTile(
        leading: Icon(Icons.document_scanner_outlined),
        title: Text('扫描与下载'),
        subtitle: Text('先在图书馆设备完成扫描。回到扫描文档，选择要保存的原文件，再选一次保存文件夹。过期的扫描件不能下载。'),
      ),
      ListTile(
        leading: Icon(Icons.history),
        title: Text('查找打印点与使用记录'),
        subtitle: Text('可查看各打印点的设备状态，或按日期和类型查询打印、复印、扫描记录。'),
      ),
    ],
  );
}

/// Private previews live only as long as the displayed page.
class _PreviewImage extends StatefulWidget {
  const _PreviewImage({super.key, required this.bytes, required this.label});
  final Uint8List bytes;
  final String label;

  @override
  State<_PreviewImage> createState() => _PreviewImageState();
}

class _PreviewImageState extends State<_PreviewImage> {
  @override
  void dispose() {
    unawaited(MemoryImage(widget.bytes).evict());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(12),
    child: InteractiveViewer(
      maxScale: 6,
      child: SizedBox.expand(
        child: Image.memory(
          widget.bytes,
          fit: BoxFit.contain,
          semanticLabel: widget.label,
          errorBuilder: (_, _, _) =>
              const Center(child: Text('此文件无法预览，可以下载后查看。')),
        ),
      ),
    ),
  );
}
