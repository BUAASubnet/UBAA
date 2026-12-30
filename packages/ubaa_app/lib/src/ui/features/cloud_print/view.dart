import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/chip_strip.dart' show UiChipStrip;
import '../../common/error_card.dart' show uiErrorDetailsAction;
import '../../shared/refresh.dart' show PullToRefresh, RefreshViewport;
import '../../common/state_panel.dart' show UiStatePanel;
import '../../shared/app_bar_slot.dart'
    show UiUtilitySyncScope, UiUtilitySyncState;
import '../../shared/create_button.dart';
import '../../shared/dialogs/confirmation.dart' show uiConfirmIrreversible;
import '../../shared/dialogs/date_range.dart' show uiShowDateRangePicker;
import '../../shared/dialogs/sheet.dart'
    show showUiSheet, UiSheetBody, uiInSheetDialog;
import '../../shared/feedback.dart';
import '../../shared/image_viewer.dart' show UiZoomableImage;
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

const _cloudPrintSyncKey = 'cloud_print';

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
    this.scopeKey,
    this.connecting = false,
  });

  final CloudPrintAccess? access;
  final Object? scopeKey;
  final bool connecting;

  @override
  State<CloudPrintView> createState() => _CloudPrintViewState();
}

class _CloudPrintViewState extends State<CloudPrintView> {
  _Section _section = _Section.queue;
  final Set<_Section> _mounted = {_Section.queue};
  bool _busy = false;

  @override
  void didUpdateWidget(covariant CloudPrintView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.access, widget.access) ||
        oldWidget.scopeKey != widget.scopeKey ||
        widget.access == null) {
      _busy = false;
      _section = _Section.queue;
      _mounted
        ..clear()
        ..add(_Section.queue);
    }
  }

  @override
  void deactivate() {
    UiUtilitySyncScope.publish(context, _cloudPrintSyncKey, null);
    super.deactivate();
  }

  Widget _buildSection(CloudPrintAccess access, _Section section) {
    if (!_mounted.contains(section)) return const SizedBox.shrink();
    final service = access.service;
    final active = _section == section;
    final child = switch (section) {
      _Section.queue || _Section.scans => _Documents(
        key: ValueKey(section),
        service: service,
        scans: section == _Section.scans,
        active: active,
        pickFiles: access.pickFiles,
        pickFolder: access.pickFolder,
        previewPdf: access.previewPdf,
        renderPdf: access.renderPdf,
        onBusy: (value) {
          if (mounted && identical(widget.access, access) && _busy != value) {
            setState(() => _busy = value);
          }
        },
      ),
      _Section.stations => _Stations(service: service, active: active),
      _Section.records => _Records(service: service, active: active),
      _Section.help => const _Help(),
    };
    return TickerMode(enabled: active, child: child);
  }

  @override
  Widget build(BuildContext context) {
    final access = widget.access;
    if (access == null) {
      if (UiUtilitySyncScope.hasScope(context)) {
        UiUtilitySyncScope.publish(context, _cloudPrintSyncKey, null);
      }
      return widget.connecting
          ? const LoadingPlaceholder()
          : const Center(child: Text('请登录学校账号后使用图书馆云打印'));
    }
    if (_section == _Section.help && UiUtilitySyncScope.hasScope(context)) {
      UiUtilitySyncScope.publish(context, _cloudPrintSyncKey, null);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: UbaaTheme.pageInsets(context, top: 8, bottom: 4),
          child: UiChipStrip(
            bleed: true,
            children: [
              for (final section in _Section.values)
                ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  label: Text(section.label),
                  selected: _section == section,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() {
                          _section = section;
                          _mounted.add(section);
                        }),
                ),
            ],
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _section.index,
            children: [
              for (final section in _Section.values)
                _buildSection(access, section),
            ],
          ),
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
        child = RefreshViewport(
          key: const ValueKey('cloud-print-error'),
          child: UiStatePanel(
            icon: Icons.cloud_off_outlined,
            title: _error(snapshot.error),
            error: error,
            action: '重试',
            onAction: retry,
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
