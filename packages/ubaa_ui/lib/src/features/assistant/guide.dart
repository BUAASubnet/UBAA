import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../theme.dart';
import 'guide_knowledge.dart';
import 'guide_public.dart';

/// 只由当前主界面提供。资料和模型都不能指定跳转目标。
typedef AssistantLink = ({String label, IconData icon, VoidCallback open});

class AssistantGuide extends StatelessWidget {
  const AssistantGuide({required this.links, super.key});
  final List<AssistantLink> links;

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: links.isEmpty ? 1 : 2,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('校园资料与导航'),
        bottom: links.isEmpty
            ? null
            : const TabBar(
                tabs: [
                  Tab(text: '查资料'),
                  Tab(text: '打开页面'),
                ],
              ),
      ),
      body: SafeArea(
        child: TabBarView(
          children: [
            const _PublicReference(),
            if (links.isNotEmpty)
              ListView(
                padding: UbaaTheme.pageInsets(context),
                children: [
                  const Text('点选后离开助手。也可以在对话中指定页面或请求更改设置。'),
                  for (final link in links)
                    ListTile(
                      leading: Icon(link.icon),
                      title: Text(link.label),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.pop(context, link),
                    ),
                ],
              ),
          ],
        ),
      ),
    ),
  );
}

class _PublicReference extends StatefulWidget {
  const _PublicReference();
  @override
  State<_PublicReference> createState() => _PublicReferenceState();
}

class _PublicReferenceState extends State<_PublicReference> {
  bool _custom = false;
  final _source = TextEditingController();
  final _scope = TextEditingController();
  final _body = TextEditingController();
  final _query = TextEditingController();
  final _answer = GlobalKey();
  String? _result;

  @override
  void dispose() {
    _source.dispose();
    _scope.dispose();
    _body.dispose();
    _query.dispose();
    super.dispose();
  }

  String _search() {
    final query = _query.text.trim();
    if (query.isEmpty) return '请输入检索关键词。';
    final source = _source.text.trim(), scope = _scope.text.trim();
    if (_custom &&
        (source.isEmpty || scope.isEmpty || _body.text.trim().isEmpty)) {
      return '请填写来源、适用范围和公开原文。';
    }
    final matches = _custom
        ? LineSplitter.split(_body.text).indexed
              .where((row) => row.$2.contains(query))
              .map((row) => '第 ${row.$1 + 1} 行：${row.$2}')
        : scheduleSectionTimes(courses: const [])
              .map((row) => '第${row.section}节 ${row.start}–${row.end}')
              .where(
                (row) =>
                    row.replaceAll(' ', '').contains(query.replaceAll(' ', '')),
              );
    final lines = matches.take(6).toList();
    if (!_custom && lines.isEmpty) {
      final card = publicCampusSearch(query);
      if (card.rows.isNotEmpty) {
        return [
          card.title,
          card.range,
          for (final row in card.rows)
            '${row.source} ${row.title}：${row.timing}',
          ...card.coverage,
          ?card.note,
        ].join('\n');
      }
      final results = publicGuideTopics
          .map(_excerpt)
          .where((text) => text.toLowerCase().contains(query.toLowerCase()))
          .toList();
      if (results.isNotEmpty) return results.join('\n\n');
    }
    if (lines.isEmpty) return '未找到匹配原文，无法据此作答。请核对学校正式发布的文件。';
    return [
      if (_custom) ...[
        '来源：$source（用户提供，未核实有效性）',
        '适用范围：$scope',
      ] else ...[
        '来源：2026—2027 学年校历（维护者确认的作息表）',
        '仅用于课表第 1–14 节时间轴，不能确定历史或特殊课程的实际时间。',
      ],
      if (lines.length > 5) '仅列出前 5 条，请缩小检索范围。',
      ...lines.take(5),
    ].join('\n');
  }

  String _excerpt(AiGuideCommand topic) {
    final card = guideReference(AiGuidePlan(command: topic));
    return [
      topic.label,
      ...card.coverage,
      card.range,
      ...card.rows.map((r) => r.timing),
    ].join('\n');
  }

  void _find() {
    FocusScope.of(context).unfocus();
    setState(() => _result = _search());
    _reveal();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_answer.currentContext case final answer?) {
        Scrollable.ensureVisible(answer);
      }
    });
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
  }) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: TextField(
      key: ObjectKey(controller),
      controller: controller,
      minLines: controller == _body ? 3 : 1,
      maxLines: controller == _body ? 5 : 1,
      decoration: InputDecoration(labelText: label, hintText: hint),
      onChanged: (_) {
        if (_result != null) setState(() => _result = null);
      },
      onSubmitted: controller == _query ? (_) => _find() : null,
    ),
  );

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: UbaaTheme.pageInsets(context),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('可查校历、校方公开资料、应用说明或自备公开资料。仅在本页检索，不联网、不保存，也不发送给模型。'),
        const SizedBox(height: 12),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('校历与资料')),
            ButtonSegment(value: true, label: Text('自备公开资料')),
          ],
          selected: {_custom},
          onSelectionChanged: (value) => setState(() {
            _custom = value.single;
            _result = null;
          }),
        ),
        if (_custom) ...[
          _field(_source, '资料来源', hint: '文件名、发布单位与日期'),
          _field(_scope, '适用范围', hint: '按原文注明对象、学期等'),
          _field(_body, '公开原文', hint: '仅粘贴已公开的校规或公告，请勿包含个人信息'),
        ],
        _field(_query, '检索关键词', hint: _custom ? '如：补考' : '如：沙河研讨间、报修、第3节'),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _find,
          icon: const Icon(Icons.search),
          label: const Text('查找原文'),
        ),
        if (!_custom)
          ExpansionTile(
            title: const Text('UBAA 应用说明'),
            children: [
              for (final topic in publicGuideTopics)
                ListTile(
                  title: Text(topic.label),
                  onTap: () {
                    setState(() => _result = _excerpt(topic));
                    _reveal();
                  },
                ),
            ],
          ),
        if (_result case final result?) ...[
          const SizedBox(height: 16),
          SelectionArea(child: Text(result, key: _answer)),
        ],
      ],
    ),
  );
}
