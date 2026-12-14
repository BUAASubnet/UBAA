import 'package:ubaa_domain/ubaa_domain.dart';

const publicCampusTitle = '北航公开资料 · 本机检索';

AiToolCard publicCampusSearch(String prompt) {
  final results = campusGuideFacts(prompt);
  final references = <CampusGuideSource, int>{};
  final rows = <AiCardRow>[];
  for (final hit in results) {
    final number = references.putIfAbsent(
      hit.source,
      () => references.length + 1,
    );
    rows.add((
      source: campusGuideLabel(number, hit.source),
      title: hit.title,
      timing: hit.text,
      location: null,
    ));
  }
  return AiToolCard(
    title: publicCampusTitle,
    range: '校方报道与通知摘要，按所标校区、对象和时间适用',
    rows: rows,
    coverage: [
      for (final e in references.entries) campusGuideReference(e.value, e.key),
    ],
    unknown: rows.isEmpty,
    note: rows.isEmpty
        ? '没有找到适用的公开依据，无法核实。请核对学校正式通知。'
        : '只列出资料能支持的内容。实时状态、临时调整、个人资格和未列事项无法核实，请以校方最新通知为准。',
  );
}
