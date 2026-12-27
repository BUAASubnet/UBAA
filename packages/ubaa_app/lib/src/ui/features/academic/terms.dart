import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/state_panel.dart';
import '../../common/tag.dart';
import '../../shared/dialogs/sheet.dart';
import '../../shared/loading.dart';

/// 返回完整学期信息，供需要名称等字段的页面使用。
Future<Term?> showAcademicTermOptionDialog(
  BuildContext context, {
  required Future<ReadResult<List<Term>>> Function(bool forceRefresh) loader,
  required String selected,
}) => showUiSheet<Term>(
  context,
  builder: (_) =>
      AcademicTermDialog(loader: loader, selected: selected, returnTerm: true),
);

class AcademicTermDialog extends StatefulWidget {
  const AcademicTermDialog({
    super.key,
    required this.loader,
    required this.selected,
    this.returnTerm = false,
  });

  final Future<ReadResult<List<Term>>> Function(bool forceRefresh) loader;
  final String selected;
  final bool returnTerm;

  @override
  State<AcademicTermDialog> createState() => _AcademicTermDialogState();
}

class _AcademicTermDialogState extends State<AcademicTermDialog> {
  late Future<ReadResult<List<Term>>> _result;

  @override
  void initState() {
    super.initState();
    _result = Future.sync(() => widget.loader(false))..ignore();
  }

  void _reload() {
    final next = Future<ReadResult<List<Term>>>.sync(() => widget.loader(true))
      ..ignore();
    setState(() {
      _result = next;
    });
  }

  /// 由 showUiSheet 打开的底部选择面板。
  @override
  Widget build(BuildContext context) => UiSheetBody(
    title: '选择学期',
    // 重新获取是低频操作，放在标题右侧；底部面板下滑或点遮罩即可关闭，不再放「取消」。
    headerActions: [
      IconButton(
        tooltip: '重新获取',
        onPressed: _reload,
        icon: const Icon(Icons.refresh),
      ),
    ],
    children: [
      FutureBuilder<ReadResult<List<Term>>>(
        future: _result,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const SizedBox(
              height: 64,
              child: Center(child: LoadingGlyph(dimension: 32)),
            );
          }
          final result = snapshot.data;
          final error =
              (snapshot.error is UiError ? snapshot.error as UiError : null) ??
              result?.partialError;
          if (error != null || snapshot.hasError || result == null) {
            return UiStatePanel(
              compact: true,
              icon: Icons.error_outline,
              title: error != null && error.title.trim().isNotEmpty
                  ? error.title
                  : '学期读取失败',
              detail: error != null && error.message.trim().isNotEmpty
                  ? error.message
                  : '请稍后重试',
              action: '重试',
              onAction: _reload,
              error: error,
            );
          }
          final terms = <String, Term>{};
          for (final term in result.data) {
            final code = term.itemCode.trim();
            if (code.isNotEmpty) {
              terms.putIfAbsent(code, () => term);
            }
          }
          if (terms.isEmpty) {
            return const UiStatePanel(
              compact: true,
              icon: Icons.event_busy_outlined,
              title: '当前暂无可选学期',
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final entry in terms.entries)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(entry.value.itemName),
                      // 与选周面板的“本周”同一标签样式。
                      if (entry.value.selected)
                        const UiTag('当前学期', tone: UiTagTone.primary),
                    ],
                  ),
                  selected: entry.key == widget.selected,
                  trailing: entry.key == widget.selected
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () {
                    if (widget.returnTerm) {
                      Navigator.of(context).pop(entry.value);
                    } else {
                      Navigator.of(context).pop(entry.key);
                    }
                  },
                ),
            ],
          );
        },
      ),
    ],
  );
}
