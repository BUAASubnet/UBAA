import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../../shared/dialogs/sheet.dart';

Future<AgendaContent?> showAgendaNoticeSheet(
  BuildContext context, {
  required Widget Function(Widget) boundary,
  required bool Function() isCurrent,
  required AgendaNoticeTarget target,
}) => showUiSheet<AgendaContent>(
  context,
  builder: (_) => boundary(_NoticeSheet(isCurrent: isCurrent, target: target)),
);

class _NoticeSheet extends StatefulWidget {
  const _NoticeSheet({required this.isCurrent, required this.target});

  final bool Function() isCurrent;
  final AgendaNoticeTarget target;

  @override
  State<_NoticeSheet> createState() => _NoticeSheetState();
}

class _NoticeSheetState extends State<_NoticeSheet> {
  String _notice = '';
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    if (_busy || _notice.trim().isEmpty || !widget.isCurrent()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final content = await widget.target.extract(_notice);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      Navigator.pop(context, widget.isCurrent() ? content : null);
    } on Object catch (error) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      setState(() {
        _busy = false;
        _error = error is AiException
            ? error.message
            : '无法提取，请补充通知内容后重试，或返回手动编辑。';
      });
    }
  }

  @override
  Widget build(BuildContext context) => UiSheetBody(
    title: '从通知提取',
    subtitle: '点击「提取」后，将发送通知原文和当前北京时间。',
    primaryAction: FilledButton(
      onPressed: _busy || _notice.trim().isEmpty ? null : _submit,
      child: Text(_busy ? '提取中…' : '提取'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('手动编辑'),
      ),
    ],
    children: [
      Text(
        '接收方：${widget.target.profile.name}（${Uri.parse(widget.target.profile.baseUrl).authority}）',
      ),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('agenda-notice-input'),
        minLines: 4,
        maxLines: 8,
        readOnly: _busy,
        decoration: const InputDecoration(labelText: '粘贴或输入通知原文'),
        onChanged: (value) => setState(() {
          _notice = value;
          _error = null;
        }),
      ),
      const SizedBox(height: 12),
      if (_error case final message?)
        Text(
          message,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        )
      else
        const Text('提取结果会替换表单中的标题、时间和地点。请核对后再保存。'),
    ],
  );
}
