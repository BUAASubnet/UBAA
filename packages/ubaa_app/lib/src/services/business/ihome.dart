part of '../assistant_business.dart';

extension on BusinessJob {
  Future<String> react(BridgeAiBusiness op) async {
    final service = ihome();
    if (service == null) return '当前账号无法使用 iHome，未提交。';
    final follow =
        op == BridgeAiBusiness.ihomeFollow ||
        op == BridgeAiBusiness.ihomeUnfollow;
    final enabled =
        op == BridgeAiBusiness.ihomeFollow ||
        op == BridgeAiBusiness.ihomeSupport;
    final kind = follow ? IhomeReaction.follow : IhomeReaction.support;
    bool? state(IhomeAppeal item) =>
        follow ? item.isFollowed : item.isSupported;
    final label = '${enabled ? '' : '取消'}${follow ? '关注' : '支持'}';
    Future<List<BusinessChoice>> load() async {
      final config = follow ? null : await service.config();
      if (config != null && !config.data.supportEnabled) return [];
      if (!await current()) return [];
      final listing = await service.page(
        IhomeQuery(
          scope: follow && !enabled ? IhomeScope.followed : IhomeScope.public,
          page: page,
          limit: IhomeQuery.defaultLimit,
          keyword: '',
          filter: IhomeFilter.all,
          categoryId: null,
        ),
      );
      if (config != null && listing.route != config.route) return [];
      if (listing.data.page != page) return [];
      more = page < listing.data.lastPage;
      final options = <BusinessChoice>[];
      for (final entry in listing.data.entries) {
        final item = entry.appeal;
        if (item.id <= 0 || state(item) != !enabled) continue;
        final text = businessLabel([
          item.category,
          item.publishedAt,
          item.content,
        ]);
        options.add(
          BusinessChoice(
            (item.id, listing.route),
            text,
            (_) async {
              final check = await service.detail(item.id);
              if (check.route != listing.route ||
                  check.data.id != item.id ||
                  check.data.content != item.content ||
                  check.data.category != item.category ||
                  state(check.data) != !enabled)
                return businessChanged;
              if (!await current()) return businessCancelled;
              onPhase?.call(AiPhase.submitting);
              final IhomeResult<IhomeAppeal> result;
              try {
                result = await service.setReaction(
                  item.id,
                  kind,
                  enabled,
                  check.route,
                );
              } on UiError catch (error) {
                // Core 在发送前拒绝路线变化，不能记成已发送但结果未知。
                if (error.code != UbaaErrorCode.invalidInput) rethrow;
                outcome = AiPhase.skipped;
                return businessChanged;
              }
              final applied =
                  result.route == check.route &&
                  result.data.id == item.id &&
                  state(result.data) == enabled;
              outcome = applied ? AiPhase.applied : AiPhase.unknown;
              return applied ? 'iHome 已$label。' : businessUnknown;
            },
            facts: {
              TargetField.name: item.content,
              TargetField.number: item.id.toString(),
              TargetField.category: item.category,
            },
            verify: () async {
              final latest = await service.detail(item.id);
              if (latest.data.id != item.id ||
                  latest.route != listing.route ||
                  state(latest.data) == null)
                return null;
              return state(latest.data) == true
                  ? '已${follow ? '关注' : '支持'}'
                  : '未${follow ? '关注' : '支持'}';
            },
          ),
        );
      }
      return options;
    }

    return choose('iHome $label', load);
  }
}
