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

class AiModelTag extends StatelessWidget {
  const AiModelTag(this.label, {this.icon, this.color, super.key});
  final String label;
  final IconData? icon;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tint = color ?? theme.colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: .09),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: tint),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(color: tint),
            ),
          ),
        ],
      ),
    );
  }
}

class AiCapabilityTags extends StatelessWidget {
  const AiCapabilityTags(this.record, {this.compact = false, super.key});
  final AiProbeRecord record;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget tag(String title, AiSupport support) {
      final (icon, color, status) = switch (support) {
        AiSupport.supported => (
          Icons.check_circle_outline,
          colors.primary,
          '支持',
        ),
        AiSupport.unsupported => (Icons.cancel_outlined, colors.error, '不支持'),
        AiSupport.unknown => (
          Icons.help_outline_rounded,
          colors.onSurfaceVariant,
          '未确认',
        ),
      };
      return Semantics(
        label: compact ? '$title $status' : null,
        excludeSemantics: compact,
        child: AiModelTag(
          compact ? title : '$title $status',
          icon: icon,
          color: color,
        ),
      );
    }

    return Wrap(
      spacing: 6,
      runSpacing: 8,
      children: [
        tag(compact ? '流式' : '流式输出', record.streaming),
        tag(compact ? '工具' : '工具调用', record.tools),
        tag(compact ? '图片' : '图片识别', record.vision),
        tag(compact ? '推理' : '思考推理', record.reasoning),
        if (compact && record.nonStreaming) const AiModelTag('普通模式'),
      ],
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
    return Semantics(
      liveRegion: true,
      child: Card.filled(
        margin: const EdgeInsets.only(bottom: 12),
        color: theme.colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                report == null ? '上次测试' : '连接测试通过',
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 12),
              AiCapabilityTags(record),
              for (final detail in [
                if (record.nonStreaming) '已切换为普通模式，回答会一次显示。',
                ?report?.streamIssue,
                ?report?.toolIssue,
                if (saveBeforeTest) '连接已修改。请保存后重新测试，以便记住本次连接的能力。',
              ])
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    detail,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
