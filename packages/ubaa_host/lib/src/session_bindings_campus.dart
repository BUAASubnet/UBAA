import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

FeatureSnapshot applyFeatureViewFilter(
  FeatureSnapshot base,
  FeatureQuery? query,
) {
  final view = query?.view;
  if (view == null || base.details.isEmpty) return base;
  final List<FeatureDetail> filtered;
  if (view == FeatureQueryView.examArranged) {
    filtered = base.details
        .where(
          (d) =>
              d.presentation is ExamPresentation &&
              (d.presentation! as ExamPresentation).arranged,
        )
        .toList(growable: false);
  } else if (view == FeatureQueryView.examNotArranged) {
    filtered = base.details
        .where(
          (d) =>
              d.presentation is ExamPresentation &&
              !(d.presentation! as ExamPresentation).arranged,
        )
        .toList(growable: false);
  } else if (view == FeatureQueryView.gradesScored) {
    filtered = base.details
        .where(
          (d) =>
              d.presentation is GradePresentation &&
              ((d.presentation! as GradePresentation).score
                      ?.trim()
                      .isNotEmpty ??
                  false),
        )
        .toList(growable: false);
  } else if (view == FeatureQueryView.gradesMissing) {
    filtered = base.details
        .where(
          (d) =>
              d.presentation is GradePresentation &&
              !((d.presentation! as GradePresentation).score
                      ?.trim()
                      .isNotEmpty ??
                  false),
        )
        .toList(growable: false);
  } else if (view == FeatureQueryView.evaluationPending) {
    filtered = base.details
        .where(
          (d) =>
              d.presentation is EvaluationCoursePresentation &&
              !(d.presentation! as EvaluationCoursePresentation).isEvaluated,
        )
        .toList(growable: false);
  } else if (view == FeatureQueryView.signinPending) {
    filtered = base.details
        .where(
          (d) =>
              d.presentation is SigninPresentation &&
              (d.presentation! as SigninPresentation).signStatus == 0,
        )
        .toList(growable: false);
  } else if (view == FeatureQueryView.signinCompleted) {
    filtered = base.details
        .where(
          (d) =>
              d.presentation is SigninPresentation &&
              (d.presentation! as SigninPresentation).signStatus == 1,
        )
        .toList(growable: false);
  } else {
    return base;
  }
  if (filtered.isEmpty && base.status == FeatureLoadStatus.success) {
    return base.copyWith(details: filtered, status: FeatureLoadStatus.empty);
  }
  return base.copyWith(details: filtered);
}

final class StoreCampusAccountService implements CampusAccountService {
  const StoreCampusAccountService(this._session, this._now);
  final AppSession _session;
  final DateTime Function() _now;

  @override
  Future<CampusAccountSnapshot> cached() async {
    try {
      final snapshot = await _session.readCachedCampusAccount();
      final store = _session.store;
      if (snapshot.identity case final identity?
          when !store.portalIdentity.value.hasData) {
        store.portalIdentity.seed(
          identity,
          updatedAt: identity.fetchedAt,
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
          updatedAt: network.fetchedAt,
          stale: false,
        );
      }
      return snapshot;
    } on BackendException catch (error) {
      throw UbaaErrorMapper.fromException(error);
    }
  }

  @override
  Future<PortalIdentity> identity() async {
    final store = _session.store;
    if (!store.campusProfile.value.hasData || store.campusProfile.value.stale) {
      unawaited(
        store.refreshCoreSlot(
          CoreSlotId.campusProfile,
          userInitiated: false,
          forceRefresh: false,
        ),
      );
    }
    unawaited(_session.refreshAccountScope());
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
    await _session.store.refreshCoreSlot(
      CoreSlotId.campusMetrics,
      userInitiated: true,
      forceRefresh: true,
    );
    final slot = _session.store.campusMetrics.value;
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
    await _session.store.refreshCoreSlot(
      CoreSlotId.networkUsage,
      userInitiated: true,
      forceRefresh: true,
    );
    final slot = _session.store.networkUsage.value;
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
