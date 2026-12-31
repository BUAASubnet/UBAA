import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/domain.dart';

import '../bridge/bridge_adapter.dart';
import '../controller/error_mapper.dart';
import 'resource_keys.dart';
import 'resource_diagnostics.dart';

DataEvidence? slotReadEvidence(Object? data) => switch (data) {
  ReadMetadata(:final evidence) => evidence,
  _ => null,
};

/// 单个资源槽位：持有正交 [SlotState<T>]、引用计数与单飞/取消栅栏。
final class ResourceSlot<T> extends ValueNotifier<SlotState<T>> {
  ResourceSlot({
    required this.staleTime,
    required this.backing,
    this.onListenerCountChanged,
    this.isDataStale,
  }) : super(SlotState<T>.initial());

  SlotFailure? onFailure;
  void Function(Object?, Duration, UiError?, Object?, StackTrace?)?
  onRemoteResult;
  final Duration staleTime;
  final ResourceBacking backing;
  final void Function(int count)? onListenerCountChanged;
  final bool Function(T data, DateTime now)? isDataStale;

  final Map<VoidCallback, int> _listenerRefs = <VoidCallback, int>{};
  int _listenerCount = 0;
  bool _pinnedVisible = false;
  int _visibleReferences = 0;
  bool _disposed = false;

  int _generation = 0;
  Future<void>? _inFlight;
  bool _inFlightForced = false;
  RequestCancellation? _cancellation;

  int get listenerCount => _listenerCount;
  bool get isVisible => _visibleReferences > 0 || _pinnedVisible;
  bool get isDisposed => _disposed;
  bool get hasInFlight => _inFlight != null;

  void setPinnedVisible(bool visible) {
    if (_pinnedVisible == visible) return;
    _pinnedVisible = visible;
    onListenerCountChanged?.call(_listenerCount);
  }

  VoidCallback retainVisibility() {
    _visibleReferences++;
    onListenerCountChanged?.call(_listenerCount);
    var released = false;
    return () {
      if (released || _disposed) return;
      released = true;
      _visibleReferences--;
      onListenerCountChanged?.call(_listenerCount);
    };
  }

  bool isStale(DateTime now) {
    final current = value;
    if (current.stale || current.updatedAt == null) return true;
    if (current.data case final data?
        when isDataStale?.call(data, now) == true) {
      return true;
    }
    return now.difference(current.updatedAt!) > staleTime;
  }

  bool isCandidateStale(Object data, DateTime now, DateTime? fetchedAt) {
    final checker = isDataStale;
    if (checker != null && data is T && checker(data as T, now)) return true;
    return fetchedAt != null && now.difference(fetchedAt) > staleTime;
  }

  void markStale() {
    if (_disposed) return;
    if (!value.stale) {
      value = value.copyWith(stale: true);
    }
  }

  void seedUntyped(
    Object data, {
    required DateTime fallbackUpdatedAt,
    bool useEvidenceTimestamp = false,
    required bool stale,
    bool preserveNewer = true,
    bool allowDuringInFlight = false,
  }) {
    final typed = data as T;
    seed(
      typed,
      updatedAt: useEvidenceTimestamp
          ? slotReadEvidence(typed)?.fetchedAt ?? fallbackUpdatedAt
          : fallbackUpdatedAt,
      stale: stale,
      preserveNewer: preserveNewer,
      allowDuringInFlight: allowDuringInFlight,
    );
  }

  void seed(
    T data, {
    required DateTime updatedAt,
    bool stale = false,
    bool preserveNewer = false,
    bool allowDuringInFlight = false,
  }) {
    if (_disposed) return;
    final inFlight = _inFlight != null;
    if (preserveNewer) {
      final current = value;
      if (inFlight && !allowDuringInFlight) {
        if (current.hasData || _inFlightForced) return;
        value = SlotState<T>(
          data: data,
          activity: current.activity == SyncActivity.initialLoading
              ? SyncActivity.silentRevalidating
              : current.activity,
          updatedAt: updatedAt,
          stale: true,
          issue: current.issue,
        );
        return;
      }
      if (current.hasData &&
          current.updatedAt != null &&
          updatedAt.isBefore(current.updatedAt!)) {
        return;
      }
      if (current.hasData &&
          current.updatedAt != null &&
          updatedAt.isAtSameMomentAs(current.updatedAt!)) {
        value = SlotState<T>(
          data: data,
          activity: inFlight && allowDuringInFlight
              ? value.activity
              : SyncActivity.idle,
          updatedAt: updatedAt,
          stale: stale || current.stale,
          issue: current.issue,
        );
        return;
      }
    }
    value = SlotState<T>(
      data: data,
      activity: inFlight && allowDuringInFlight
          ? value.activity
          : SyncActivity.idle,
      updatedAt: updatedAt,
      stale: stale,
      issue: inFlight && allowDuringInFlight ? value.issue : null,
    );
  }

  Future<void> loadUntyped({
    required Future<Object?> Function(RequestCancellation? cancellation)
    fetcher,
    required bool userInitiated,
    required DateTime Function() now,
    bool forceRefresh = false,
    bool supersedeInFlight = false,
    bool preferSilentWhenEmpty = false,
    VoidCallback? beforeFetch,
  }) => _loadRaw(
    fetcher: fetcher,
    decode: (raw) => raw is ReadResult<T> ? raw.data : raw as T?,
    userInitiated: userInitiated,
    now: now,
    forceRefresh: forceRefresh,
    supersedeInFlight: supersedeInFlight,
    preferSilentWhenEmpty: preferSilentWhenEmpty,
    beforeFetch: beforeFetch,
  );

  Future<void> load({
    required Future<T?> Function(RequestCancellation? cancellation) fetcher,
    required bool userInitiated,
    required DateTime Function() now,
    bool forceRefresh = false,
    bool supersedeInFlight = false,
    bool preferSilentWhenEmpty = false,
    VoidCallback? beforeFetch,
  }) => _loadRaw(
    fetcher: fetcher,
    decode: (raw) => raw as T?,
    userInitiated: userInitiated,
    now: now,
    forceRefresh: forceRefresh,
    supersedeInFlight: supersedeInFlight,
    preferSilentWhenEmpty: preferSilentWhenEmpty,
    beforeFetch: beforeFetch,
  );

  Future<void> _loadRaw({
    required Future<Object?> Function(RequestCancellation? cancellation)
    fetcher,
    required T? Function(Object? raw) decode,
    required bool userInitiated,
    required DateTime Function() now,
    bool forceRefresh = false,
    bool supersedeInFlight = false,
    bool preferSilentWhenEmpty = false,
    VoidCallback? beforeFetch,
  }) {
    if (_disposed) return Future<void>.value();
    final existing = _inFlight;
    final replacesInFlight =
        supersedeInFlight || (forceRefresh && !_inFlightForced);
    if (existing != null && !replacesInFlight) {
      if (userInitiated && value.activity != SyncActivity.userRefreshing) {
        value = value.copyWith(
          activity: value.hasData
              ? SyncActivity.userRefreshing
              : SyncActivity.initialLoading,
        );
      }
      return existing;
    }
    if (!supersedeInFlight && !forceRefresh && !isStale(now())) {
      return Future<void>.value();
    }
    final previousCancellation = _cancellation;
    final cancellation = RequestCancellation();
    _cancellation = cancellation;
    final generation = ++_generation;
    _inFlightForced = forceRefresh;
    previousCancellation?.cancel();
    beforeFetch?.call();
    final activity = !value.hasData
        ? (preferSilentWhenEmpty
              ? SyncActivity.silentRevalidating
              : SyncActivity.initialLoading)
        : (userInitiated
              ? SyncActivity.userRefreshing
              : SyncActivity.silentRevalidating);
    value = value.copyWith(activity: activity, clearIssue: userInitiated);

    final future = _executeLoad(
      fetcher: fetcher,
      decode: decode,
      cancellation: cancellation,
      generation: generation,
      background: !userInitiated,
      now: now,
    );
    _inFlight = future;
    return future;
  }

  Future<void> _executeLoad({
    required Future<Object?> Function(RequestCancellation? cancellation)
    fetcher,
    required T? Function(Object? raw) decode,
    required RequestCancellation cancellation,
    required int generation,
    required bool background,
    required DateTime Function() now,
  }) async {
    final watch = Stopwatch()..start();
    try {
      final raw = await fetcher(cancellation);
      if (_disposed || generation != _generation || cancellation.isCancelled) {
        return;
      }
      onRemoteResult?.call(raw, watch.elapsed, null, null, null);
      final result = decode(raw);
      if (result != null) {
        value = SlotState<T>(
          data: diagnosePartial<T>(
            result,
            onFailure,
            watch.elapsed,
            background,
          ),
          activity: SyncActivity.idle,
          updatedAt:
              slotReadEvidence(result)?.fetchedAt ??
              slotReadEvidence(raw)?.fetchedAt ??
              now(),
          stale: false,
        );
      } else {
        value = value.copyWith(
          activity: SyncActivity.idle,
          clearIssue: true,
          stale: false,
        );
      }
    } on Object catch (error, stack) {
      if (_disposed || generation != _generation || cancellation.isCancelled) {
        return;
      }
      final issue =
          onFailure?.call(error, stack, watch.elapsed, background) ??
          UbaaErrorMapper.fromObject(error);
      onRemoteResult?.call(null, watch.elapsed, issue, error, stack);
      value = value.copyWith(
        activity: SyncActivity.idle,
        issue: issue,
        stale: value.hasData,
      );
    } finally {
      if (generation == _generation) {
        _inFlight = null;
        _inFlightForced = false;
        _cancellation = null;
      }
    }
  }

  void recordFailure(UiError issue) {
    if (!_disposed) {
      value = value.copyWith(
        issue: onFailure?.call(issue, StackTrace.current, null, true) ?? issue,
        stale: true,
      );
    }
  }

  void cancelInFlight() {
    _generation++;
    _cancellation?.cancel();
    _cancellation = null;
    _inFlight = null;
    _inFlightForced = false;
    if (!_disposed && value.isBusy) {
      value = value.copyWith(activity: SyncActivity.idle);
    }
  }

  void reset() {
    cancelInFlight();
    if (!_disposed) {
      value = SlotState<T>.initial();
    }
  }

  @override
  void addListener(VoidCallback listener) {
    if (_disposed) return;
    super.addListener(listener);
    _listenerRefs.update(listener, (count) => count + 1, ifAbsent: () => 1);
    _listenerCount++;
    onListenerCountChanged?.call(_listenerCount);
  }

  @override
  void removeListener(VoidCallback listener) {
    if (_disposed) return;
    super.removeListener(listener);
    final count = _listenerRefs[listener];
    if (count == null) return;
    if (count <= 1) {
      _listenerRefs.remove(listener);
    } else {
      _listenerRefs[listener] = count - 1;
    }
    if (_listenerCount > 0) {
      _listenerCount--;
      onListenerCountChanged?.call(_listenerCount);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    cancelInFlight();
    _listenerRefs.clear();
    _listenerCount = 0;
    super.dispose();
  }
}
