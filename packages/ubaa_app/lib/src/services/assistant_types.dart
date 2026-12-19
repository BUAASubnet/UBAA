enum BridgeAiBusiness {
  bykcDeselect,
  bykcSelect,
  bykcSignIn,
  bykcSignOut,
  evaluation,
}

class BridgeAiRefresh {
  final String term;
  final String from;
  final String to;
  final List<BridgeAiSource> sources;

  const BridgeAiRefresh({
    required this.term,
    required this.from,
    required this.to,
    required this.sources,
  });
}

enum BridgeAiSource { schedule, exam, spoc, judge, personal, cgyy }
