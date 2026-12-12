import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'classroom_format.dart' show mediaClock;
import 'classroom_panels.dart' show ClassroomLoad;

/// 单次打开绑定一节回放。只返回资料中的时间，不解析模型文本里的链接或时间。
class RecordingStudySheet extends StatefulWidget {
  const RecordingStudySheet({
    super.key,
    required this.service,
    required this.courseId,
    required this.subId,
    required this.resourceGuid,
    required this.title,
    required this.transcript,
    required this.summary,
    required this.canSeek,
  });
  final RecordingStudyService service;
  final String courseId, subId, resourceGuid, title;
  final ClassroomLoad<ClassroomTranscript> transcript;
  final ClassroomLoad<ClassroomSummary> summary;
  final bool Function() canSeek;
  @override
  State<RecordingStudySheet> createState() => _RecordingStudySheetState();
}

class _RecordingStudySheetState extends State<RecordingStudySheet> {
  final _text = TextEditingController();
  late final StreamSubscription<void> _changes;
  StreamSubscription<RecordingStudyReply>? _active;
  late final Future<List<AiModelProfile>> _profiles;
  var _task = RecordingStudyTask.question;
  String? _error;
  RecordingStudyReply? _reply;

  @override
  void initState() {
    super.initState();
    _profiles = widget.service.profiles();
    _changes = widget.service.recordingInvalidated.listen((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) {
        Navigator.of(context).removeRoute(route);
      }
    });
  }

  @override
  void dispose() {
    unawaited(_changes.cancel());
    unawaited(_active?.cancel());
    _text.dispose();
    super.dispose();
  }

  void _send(AiModelProfile profile) {
    final prompt = _text.text.trim();
    FocusScope.of(context).unfocus();
    if (prompt.isEmpty && _task != RecordingStudyTask.review) {
      setState(
        () => _error = _task == RecordingStudyTask.weakness
            ? '请描述你没听懂或容易出错的地方。'
            : '请输入本节课的问题。',
      );
      return;
    }
    if (prompt.contains('://')) {
      setState(() => _error = '请移除链接，只输入问题或主题。');
      return;
    }
    final request = RecordingStudyRequest(
      courseId: widget.courseId,
      subId: widget.subId,
      resourceGuid: widget.resourceGuid,
      task: _task,
      prompt: prompt,
      transcript: widget.transcript.state.value.data,
      summary: widget.summary.state.value.data,
    );
    setState(() {
      _error = null;
      _reply = null;
      _active = widget.service
          .askRecording(request, expectedProfile: profile)
          .listen(
            (reply) {
              if (mounted) setState(() => _reply = reply);
            },
            onError: (Object error) {
              if (mounted) {
                setState(
                  () => _error = error is AiException
                      ? error.message
                      : '课堂问答暂时不可用',
                );
              }
            },
            onDone: () {
              if (mounted) setState(() => _active = null);
            },
          );
    });
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '课堂问答',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                CloseButton(),
              ],
            ),
            Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 12),
            FutureBuilder(
              future: _profiles,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return const Text('无法读取当前账号的模型服务，请重新打开课堂。');
                }
                if (!snapshot.hasData) return const LinearProgressIndicator();
                final profile = snapshot.data!.firstOrNull;
                if (profile == null) return const Text('请先在 UBAA 助手中添加模型服务。');
                return ListenableBuilder(
                  listenable: Listenable.merge([
                    widget.transcript.state,
                    widget.summary.state,
                  ]),
                  builder: (context, _) => _form(profile),
                );
              },
            ),
            if (_error case final message?)
              Text(
                message,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (_reply case final reply?) ..._answer(reply),
          ],
        ),
      ),
    ),
  );

  Widget _tasks(bool busy) => Wrap(
    spacing: 8,
    children: [
      for (final task in RecordingStudyTask.values)
        ChoiceChip(
          label: Text(switch (task) {
            RecordingStudyTask.question => '提问',
            RecordingStudyTask.review => '重点复习',
            RecordingStudyTask.weakness => '薄弱点',
          }),
          selected: _task == task,
          showCheckmark: false,
          onSelected: busy
              ? null
              : (_) {
                  if (task != _task) {
                    setState(() {
                      _task = task;
                      _reply = null;
                      _error = null;
                      _text.clear();
                    });
                  }
                },
        ),
    ],
  );

  Widget _form(AiModelProfile profile) {
    final text = widget.transcript.state.value,
        notes = widget.summary.state.value;
    if (text.connectionState != ConnectionState.done ||
        notes.connectionState != ConnectionState.done) {
      return const Text('正在读取本节课堂资料…');
    }
    final summary = notes.data;
    if ((text.data?.segments.isEmpty ?? true) &&
        (summary == null ||
            (summary.chapters.isEmpty &&
                summary.qa.isEmpty &&
                (summary.summary?.trim().isEmpty ?? true)))) {
      return Column(
        children: [
          const Text('本节暂无可用转写或课堂资料，无法回答。'),
          if (text.hasError || notes.hasError)
            TextButton(
              onPressed: () {
                if (text.hasError) unawaited(widget.transcript.reload());
                if (notes.hasError) unawaited(widget.summary.reload());
              },
              child: const Text('重新读取'),
            ),
        ],
      );
    }
    final busy = _active != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (text.hasError || notes.hasError) const Text('部分资料读取失败，只能依据其余资料。'),
        _tasks(busy),
        const SizedBox(height: 10),
        TextField(
          controller: _text,
          onChanged: (_) {
            if (_reply != null || _error != null) {
              setState(() {
                _reply = null;
                _error = null;
              });
            }
          },
          enabled: !busy,
          minLines: 1,
          maxLines: 3,
          maxLength: _task == RecordingStudyTask.review ? 80 : 500,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            hintText: switch (_task) {
              RecordingStudyTask.question => '这节课里，什么是…',
              RecordingStudyTask.review => '输入主题关键词，留空复习本节',
              RecordingStudyTask.weakness => '我在这一步容易出错…',
            },
          ),
        ),
        if (_task == RecordingStudyTask.weakness)
          const Text('仅根据你自述的困惑整理建议，不评判掌握程度。'),
        Text(
          '本轮将把输入和本节最多 3 条相关引文（逐字稿、章节、问答或摘要，含可用时间）发给 ${profile.name} · ${profile.model}（${Uri.parse(profile.baseUrl).authority}）。不发送回放链接，UBAA 不保存本轮问答。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 10),
        if (busy) ...[
          const LinearProgressIndicator(),
          TextButton(
            onPressed: () {
              unawaited(_active?.cancel());
              setState(() => _active = null);
            },
            child: const Text('停止生成'),
          ),
        ] else
          FilledButton(
            onPressed: () => _send(profile),
            child: const Text('同意并发送'),
          ),
      ],
    );
  }

  List<Widget> _answer(RecordingStudyReply reply) => [
    const Divider(height: 24),
    if (reply.coverage case final message?) Text(message),
    Text(
      reply.answer ??
          (reply.citations.isEmpty
              ? '没有找到可引用的证据，请换用本节关键词或查看逐字稿。'
              : '没有足够的引用支持回答，请查看本机片段。'),
    ),
    for (final citation in reply.citations) _citation(citation),
  ];

  Widget _citation(RecordingCitation citation) {
    final begin = citation.beginMs;
    final position = begin == null ? null : Duration(milliseconds: begin);
    final available = position != null && widget.canSeek();
    final stamp = position == null
        ? '无时间标记'
        : '${available ? '回放' : '无法定位'} ${mediaClock(position)}';
    return Card(
      child: ListTile(
        title: Text('[${citation.number}] ${citation.source} · $stamp'),
        subtitle: Text([citation.excerpt, ?citation.answer].join('\n')),
        trailing: available ? const Icon(Icons.play_circle_outline) : null,
        onTap: available ? () => Navigator.of(context).pop(position) : null,
      ),
    );
  }
}
