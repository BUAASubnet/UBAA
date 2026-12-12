part of '../assistant_records.dart';

extension RecordRequest on AssistantRecords {
  Future<BridgeRecordState> request(
    BridgeRecordQuery? query, {
    required AiRecordSelection? selected,
    required String prompt,
    required String owner,
    required Future<bool> Function() valid,
    required void Function(AiToolCard) deliver,
  }) async {
    if (selected != null) {
      if (query != null) return BridgeRecordState.cancelled;
      return read(selected, owner: owner, valid: valid, deliver: deliver);
    }
    if (query == null) return BridgeRecordState.cancelled;
    final topic = switch (query.topic) {
      BridgeRecordTopic.grades => AiReadTopic.grades,
      BridgeRecordTopic.boya => AiReadTopic.boya,
      BridgeRecordTopic.boyaChosen => AiReadTopic.boyaChosen,
      BridgeRecordTopic.boyaProgress => AiReadTopic.boyaProgress,
      BridgeRecordTopic.course => AiReadTopic.course,
      BridgeRecordTopic.spoc => AiReadTopic.spoc,
      BridgeRecordTopic.judge => AiReadTopic.judge,
      BridgeRecordTopic.judgeAll => AiReadTopic.judgeAll,
      BridgeRecordTopic.profile => AiReadTopic.profile,
      BridgeRecordTopic.card => AiReadTopic.card,
      BridgeRecordTopic.mail => AiReadTopic.mail,
      BridgeRecordTopic.network => AiReadTopic.network,
      BridgeRecordTopic.finance => AiReadTopic.finance,
      BridgeRecordTopic.health => AiReadTopic.health,
      BridgeRecordTopic.loans => AiReadTopic.loans,
      BridgeRecordTopic.seats => AiReadTopic.seats,
      BridgeRecordTopic.rooms => AiReadTopic.rooms,
      BridgeRecordTopic.hangzhou => AiReadTopic.hangzhou,
      BridgeRecordTopic.ihome => AiReadTopic.ihome,
      BridgeRecordTopic.ihomePublic => AiReadTopic.ihomePublic,
      BridgeRecordTopic.notices => AiReadTopic.notices,
      BridgeRecordTopic.exercise => AiReadTopic.exercise,
    };
    if (!allowsRecordRead(prompt, topic)) {
      return BridgeRecordState.needsSelection;
    }
    // 模型不能构造筛选文本。只取本次用户原话中的连续片段，条件无效时不能扩大为全量查询。
    String? extract(BridgeRecordSpan? span, int limit) {
      if (span == null) return '';
      if (span.start < 0 ||
          span.end <= span.start ||
          span.end - span.start > limit ||
          span.end > prompt.runes.length) {
        return null;
      }
      final text = String.fromCharCodes(
        prompt.runes.skip(span.start).take(span.end - span.start),
      ).trim();
      return text.isEmpty || text.length > limit ? null : text;
    }

    final filter = extract(query.filter, 100);
    final term = extract(query.term, 64);
    final page = query.page ?? 1;
    if (filter == null ||
        term == null ||
        page < 1 ||
        (!topic.paged && page != 1) ||
        (filter.isNotEmpty && topic.hint == null) ||
        (term.isNotEmpty && topic != AiReadTopic.grades)) {
      return BridgeRecordState.needsSelection;
    }
    return read(
      AiRecordSelection(topic, filter: filter, term: term, page: page),
      owner: owner,
      valid: valid,
      deliver: deliver,
    );
  }
}
