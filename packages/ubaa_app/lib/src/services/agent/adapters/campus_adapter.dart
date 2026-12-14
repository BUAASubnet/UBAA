part of 'domain_reader.dart';

typedef _Campus = BridgeCampusInfoScope;
BridgeMetricAmount _amount(CampusAmount amount) =>
    BridgeMetricAmount(value: amount.value, unit: amount.unit);

extension CampusRead on DomainReader {
  Future<BridgeCampusInfoPage> campus(
    BridgeCampusInfoRequest request,
    ConnectionMode? route,
    bool offline,
  ) async {
    final campus = store.accountScopeSnapshot.effectiveCampus.label;
    switch (request.scope) {
      case _Campus.appStatus:
        return BridgeCampusInfoPage(
          appStatus: BridgeAppStatus(
            route:
                (route ??
                        store.scheduleWeeks.value.data?.resolvedRoute ??
                        store.scheduleTerms.value.data?.resolvedRoute)
                    ?.name ??
                'unknown',
            online: !offline,
            campus: campus,
          ),
          stale: false,
          partial: false,
        );
      case _Campus.campusGuide:
        return BridgeCampusInfoPage(
          campusGuide: [
            for (final hit in campusGuideFacts(request.query))
              BridgeGuideTopic(topic: hit.title, summary: hit.text),
          ],
          stale: false,
          partial: false,
        );
      case _Campus.profile:
        final portal = store.portalIdentity;
        await _refresh(
          portal,
          () => store.refreshCoreSlot(
            CoreSlotId.portalIdentity,
            userInitiated: false,
            forceRefresh: force,
          ),
        );
        var department = portal.value.data?.department.trim() ?? '';
        if (department.isEmpty) {
          final profile = store.campusProfile;
          department = profile.value.data?.department?.trim() ?? '';
          if (department.isNotEmpty) {
            evidence(profile.value.data?.profileEvidence, profile.staleTime);
            stale |=
                profile.value.issue != null ||
                profile.isStale(store.currentTimestamp());
          }
        } else {
          stale |=
              portal.value.issue != null ||
              portal.isStale(store.currentTimestamp());
        }
        return BridgeCampusInfoPage(
          profile: BridgeDepartment(
            department: department,
            campus: store.accountScopeSnapshot.effectiveCampus.label,
          ),
          partial: partial || department.isEmpty,
          stale: stale,
        );
      case _Campus.campusCard:
      case _Campus.unreadMailCount:
      case _Campus.network:
        return _metrics(request.scope);
      case _Campus.exerciseProgress:
        allow(FeatureId.ygdk);
        final data = await core(CoreSlotId.ygdk, store.ygdk);
        final info = data.overview;
        if (info is! YgdkOverview) _changed();
        return BridgeCampusInfoPage(
          exerciseProgress: [
            for (final (period, count, target) in [
              ('term', info.termCount, info.termTarget),
              ('month', info.monthCount, info.monthTarget),
              ('week', info.weekCount, info.weekTarget),
              ('day', info.dayCount, null),
            ])
              if (count != null)
                BridgeExerciseProgress(
                  period: period,
                  completedCount: count,
                  targetCount: target,
                ),
          ],
          partial: partial,
          stale: stale,
        );
      case _Campus.finance:
        return _finance();
      case _Campus.fitness:
        return _fitness(request.term);
    }
  }

  Future<BridgeCampusInfoPage> _metrics(_Campus scope) async {
    if (scope == _Campus.network) {
      final usage = await core(CoreSlotId.networkUsage, store.networkUsage);
      final balance = store.campusMetrics.value.data?.networkBalance;
      return BridgeCampusInfoPage(
        network: [
          for (final item in usage.products)
            BridgeNetworkFact(
              product: item.productName,
              used: _amount(item.used),
              remaining: item.freeRemaining == null
                  ? null
                  : _amount(item.freeRemaining!),
              billableRemaining: item.billableRemaining == null
                  ? null
                  : _amount(item.billableRemaining!),
              balance: balance is CampusMetricValue<CampusAmount>
                  ? _amount(balance.value)
                  : null,
            ),
        ],
        stale: stale,
        partial: partial,
      );
    }
    final metrics = await core(CoreSlotId.campusMetrics, store.campusMetrics);
    if (scope == _Campus.campusCard) {
      final card = metrics.cardBalance;
      if (card is! CampusMetricValue<CampusAmount>) _changed();
      return BridgeCampusInfoPage(
        campusCard: _amount(card.value),
        partial: partial,
        stale: stale,
      );
    }
    final mail = metrics.unreadMail;
    if (mail is! CampusMetricValue<int>) _changed();
    return BridgeCampusInfoPage(
      unreadCount: mail.value,
      partial: partial,
      stale: stale,
    );
  }

  Future<BridgeCampusInfoPage> _finance() async {
    FinanceSnapshot? data;
    try {
      data = await client.fetchFinanceIncomes();
    } on UiError catch (error) {
      if (requiresAgentAuth(error)) rethrow;
      stale = true;
    } on Exception catch (error) {
      if (!canDegradeRead(error)) rethrow;
      stale = true;
    }
    if (data == null) {
      await check();
      data = await client.readCachedFinance();
    }
    if (data == null) _changed();
    return BridgeCampusInfoPage(
      finance: [
        for (final item in data.entries)
          BridgeIncomeFact(
            date: item.recordedDate,
            category: item.projectName ?? item.project,
            amount: item.amountCents == null ? null : item.amountCents! / 100,
            paid: item.paidCents == null ? null : item.paidCents! / 100,
          ),
      ],
      partial: data.entries.length < data.total,
      stale: stale || data.fromCache,
    );
  }

  Future<BridgeCampusInfoPage> _fitness(String? term) async {
    var page = await client.fetchHealthCloudPage();
    if (term != null) {
      final year =
          page.years.where((year) => '${year.year}' == term).singleOrNull ??
          _changed();
      if (year.key.isEmpty) _changed();
      if (year.key != page.selectedYear) {
        await check();
        final resolved = await client.fetchHealthCloudPage(year: year.key);
        if (resolved.selectedYear != year.key || resolved.route != page.route)
          _changed();
        page = resolved;
      }
    }
    final year =
        page.years
            .where((year) => year.key == page.selectedYear)
            .singleOrNull
            ?.year
            .toString() ??
        term ??
        _changed();
    final report = page.report ?? _changed();
    return BridgeCampusInfoPage(
      fitness: [
        for (final item in report.events)
          BridgeFitnessFact(
            term: year,
            item: item.name,
            score: item.score?.toDouble(),
            level: item.grade,
            result: item.result,
          ),
      ],
      partial: false,
      stale: false,
    );
  }
}
