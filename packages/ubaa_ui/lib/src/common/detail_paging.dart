final class FeatureDetailPaging {
  const FeatureDetailPaging({
    this.generation = 0,
    this.loading = false,
    this.error,
    this.hasMore = false,
    this.onLoadMore,
  });

  final int generation;
  final bool loading;
  final String? error;
  final bool hasMore;
  final Future<void> Function()? onLoadMore;
}
