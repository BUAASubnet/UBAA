import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

class AiModelPicker extends StatefulWidget {
  const AiModelPicker({required this.models, super.key});
  final List<String> models;

  @override
  State<AiModelPicker> createState() => _AiModelPickerState();
}

class _AiModelPickerState extends State<AiModelPicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final visible = _query.isEmpty
        ? widget.models
        : widget.models
              .where((id) => id.toLowerCase().contains(_query))
              .toList();
    return Scaffold(
      appBar: AppBar(title: const Text('选择模型')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                onChanged: (text) =>
                    setState(() => _query = text.trim().toLowerCase()),
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: '搜索模型名称',
                ),
              ),
            ),
            Expanded(
              child: visible.isEmpty
                  ? const Center(child: Text('没有匹配的模型，可返回手动填写'))
                  : ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (context, i) => ListTile(
                        title: Text(visible[i]),
                        onTap: () => Navigator.pop(context, visible[i]),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class AiProbeDetails extends StatelessWidget {
  const AiProbeDetails({
    required this.record,
    this.report,
    this.saveBeforeTest = false,
    super.key,
  });
  final AiProbeRecord record;
  final AiCapabilities? report;
  final bool saveBeforeTest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final structured = switch (record.structuredOutput) {
      null => '未测试',
      true => '通过',
      false => '未通过',
    };
    return Semantics(
      liveRegion: true,
      child: Card.filled(
        margin: const EdgeInsets.symmetric(vertical: 10),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                report == null ? '上次测试' : '文本回答可用',
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              Text(
                record.nonStreaming
                    ? '流式输出：已切换为普通模式，回答会一次显示。'
                    : record.streaming
                    ? '流式输出：已收到多段文本'
                    : '流式输出：仅收到一段文本，尚未验证增量输出。',
              ),
              if (report?.streamIssue case final issue?) Text(issue),
              Text(
                record.tools
                    ? '工具调用：已执行本机测试工具'
                    : '工具调用：${report?.toolIssue ?? '未通过，请改用支持工具调用的模型。'}',
              ),
              Text('结构化输出：$structured'),
              if (saveBeforeTest) const Text('连接已修改。请保存后重新测试，以便记住本次连接的能力。'),
            ],
          ),
        ),
      ),
    );
  }
}
