import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';

final class StoreCampusAccountService implements CampusAccountService {
  StoreCampusAccountService(this._session, this._now)
    : _auth = _session.current;
  final AuthenticatedSession _auth;
  final AppSession _session;
  final DateTime Function() _now;

  @override
  Future<CampusAccountSnapshot> cached() async {
    try {
      final snapshot = await _auth.readCachedCampusAccount();
      final store = _auth.store;
      if (snapshot.identity case final identity?
          when !store.portalIdentity.value.hasData) {
        store.portalIdentity.seed(
          identity,
          updatedAt: identity.fetchedAtTime,
          stale: false,
        );
      }
      if (snapshot.metrics case final metrics?
          when !store.campusMetrics.value.hasData) {
        store.campusMetrics.seed(metrics, updatedAt: _now(), stale: false);
      }
      if (snapshot.network case final network?
          when !store.networkUsage.value.hasData) {
        store.networkUsage.seed(
          network,
          updatedAt: network.fetchedAtTime,
          stale: false,
        );
      }
      return snapshot;
    } on BackendException catch (error) {
      throw UbaaErrorMapper.fromException(error);
    }
  }

  @override
  Future<PortalProfile> identity() async {
    final store = _auth.store;
    if (!store.campusProfile.value.hasData || store.campusProfile.value.stale) {
      unawaited(
        store.refreshCoreSlot(
          CoreSlotId.campusProfile,
          userInitiated: false,
          forceRefresh: false,
        ),
      );
    }
    if (_auth.isActive) unawaited(_session.refreshAccountScope());
    await store.refreshCoreSlot(
      CoreSlotId.portalIdentity,
      userInitiated: true,
      forceRefresh: true,
    );
    final slot = store.portalIdentity.value;
    if (slot.issue != null) throw slot.issue!;
    final data = slot.data;
    if (data == null) {
      throw const UiError(
        code: UbaaErrorCode.upstreamUnavailable,
        title: '身份信息暂不可用',
        message: '未能取得门户身份信息',
      );
    }
    return data;
  }

  @override
  Future<CampusMetrics> metrics() async {
    await _auth.store.refreshCoreSlot(
      CoreSlotId.campusMetrics,
      userInitiated: true,
      forceRefresh: true,
    );
    final slot = _auth.store.campusMetrics.value;
    if (slot.issue != null) throw slot.issue!;
    final data = slot.data;
    if (data == null) {
      throw const UiError(
        code: UbaaErrorCode.upstreamUnavailable,
        title: '账户信息暂不可用',
        message: '未能取得校园账户信息',
      );
    }
    return data;
  }

  @override
  Future<NetworkUsage> networkUsage() async {
    await _auth.store.refreshCoreSlot(
      CoreSlotId.networkUsage,
      userInitiated: true,
      forceRefresh: true,
    );
    final slot = _auth.store.networkUsage.value;
    if (slot.issue != null) throw slot.issue!;
    final data = slot.data;
    if (data == null) {
      throw const UiError(
        code: UbaaErrorCode.upstreamUnavailable,
        title: '流量信息暂不可用',
        message: '未能取得校园网流量信息',
      );
    }
    return data;
  }
}

CampusAccountOverview computeCampusOverview(
  ResourceStore _store,
  DateTime Function() _now,
) {
  final portalSlot = _store.portalIdentity.value;
  final profileSlot = _store.campusProfile.value;
  final metricsSlot = _store.campusMetrics.value;
  final networkSlot = _store.networkUsage.value;
  final user = profileSlot.data;
  final hasDepartment = user?.department?.trim().isNotEmpty == true;
  final fallbackIdentity = hasDepartment
      ? PortalProfile(
          identity: '',
          department: user!.department!.trim(),
          fetchedAt:
              (profileSlot.updatedAt ?? _now()).millisecondsSinceEpoch ~/ 1000,
        )
      : null;
  final identity =
      (portalSlot.data != null || portalSlot.isBusy || portalSlot.issue != null)
      ? _toCampusSection(portalSlot.data ?? fallbackIdentity, portalSlot)
      : _toCampusSection(fallbackIdentity, profileSlot);
  final metrics = _toCampusSection(metricsSlot.data, metricsSlot);
  final network = _toCampusSection(networkSlot.data, networkSlot);
  return CampusAccountOverview(
    identity: identity,
    metrics: metrics,
    network: network,
  );
}

CampusSection<T> _toCampusSection<T>(T? data, SlotState<dynamic> slot) {
  if (slot.isBusy && data == null) return const CampusSection.loading();
  if (slot.issue != null) {
    return CampusSection.failed(
      slot.issue!.message,
      data,
      slot.issue!.code,
      slot.issue,
    );
  }
  if (slot.isBusy && data != null) return CampusSection.loading(data);
  if (data != null) return CampusSection.ready(data);
  return const CampusSection.idle();
}
