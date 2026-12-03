import 'dart:async';
import 'dart:convert';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

/// 同一宿主的组件发布协调器，账号变更先撤销旧原生发布代次。
final class ScheduleWidgetPublisher {
  ScheduleWidgetPublisher(this.gateway);
  final ScheduleWidgetGateway gateway;
  int _generation = 0;
  Future<void> _beginTail = Future.value();
  Future<void> _publishTail = Future.value();
  Future<String?>? _revocation;
  int _ownerGeneration = 0;
  String? _owner, _published;
  ScheduleWidgetSnapshot? _publishedSnapshot;
  String? _confirmedOwner;
  bool _nativeOwnerConfirmed = false;
  bool _initialized = false, _disposed = false;
  Timer? _timer;
  Completer<void>? _waiting;

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
    _waiting?.complete();
    _waiting = null;
  }

  Future<void> update(
    String? owner,
    Future<ScheduleWidgetSnapshot> Function(bool Function()) read, {
    bool immediate = false,
  }) {
    if (_disposed) return Future.value();
    _cancelTimer();
    final generation = ++_generation;
    final changed = !_initialized || owner != _owner;
    final needsRevocation =
        changed || !_nativeOwnerConfirmed || owner != _confirmedOwner;
    _initialized = true;
    _owner = owner;
    if (changed) {
      _published = null;
      _publishedSnapshot = null;
      _publishTail = Future.value();
      _revocation = null;
      _ownerGeneration++;
    }
    final ownerGeneration = _ownerGeneration;
    bool current() => !_disposed && generation == _generation;
    Future<String?> begin({required bool revoke}) {
      final task = _beginTail.then<String?>((_) async {
        if (!revoke && !current()) return null;
        final scope = await gateway.begin(owner);
        _confirmedOwner = owner;
        _nativeOwnerConfirmed = true;
        return scope;
      });
      _beginTail = task.then<void>((_) {}, onError: (Object _) {});
      return task;
    }

    Future<void> run() async {
      if (owner == null) {
        final revocation = _revocation ??= begin(revoke: true);
        try {
          await revocation;
        } on Object {
          if (identical(revocation, _revocation)) _revocation = null;
          rethrow;
        }
        return;
      }
      final scope = needsRevocation ? await begin(revoke: true) : null;
      if (!current()) return;
      final value = await read(current);
      if (!current() || value.owner != owner) return;
      final delivery = _publishTail.then((_) async {
        if (!current()) return;
        if (_publishedSnapshot != null &&
            _sameSnapshot(_publishedSnapshot!, value)) {
          return;
        }
        final encoded = jsonEncode(value.toJson());
        if (!current() || encoded == _published) return;
        final validScope = scope ?? await begin(revoke: false);
        if (!current() || validScope == null) return;
        await gateway.publish(validScope, value);
        if (!_disposed && ownerGeneration == _ownerGeneration) {
          _published = encoded;
          _publishedSnapshot = value;
        }
      });
      _publishTail = delivery.then<void>((_) {}, onError: (Object _) {});
      await delivery;
    }

    if (needsRevocation || immediate || owner == null) return run();
    final done = _waiting = Completer<void>();
    _timer = Timer(const Duration(milliseconds: 1500), () {
      _waiting = null;
      _timer = null;
      done.complete(run());
    });
    return done.future;
  }

  void dispose() {
    _disposed = true;
    _cancelTimer();
    _generation++;
  }
}

bool _sameSnapshot(ScheduleWidgetSnapshot a, ScheduleWidgetSnapshot b) =>
    a.owner == b.owner &&
    a.dayStart == b.dayStart &&
    _sameRowsList(a.semesters, b.semesters) &&
    _sameRowsList(a.upNext, b.upNext) &&
    _sameRowsList(a.today, b.today) &&
    _sameRowsList(a.todo, b.todo);

bool _sameRowsList(
  List<Map<String, Object?>>? a,
  List<Map<String, Object?>>? b,
) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!_sameMap(a[i], b[i])) return false;
  }
  return true;
}

bool _sameMap(Map<String, Object?> a, Map<String, Object?> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key) ||
        !_sameJsonValue(entry.value, b[entry.key])) {
      return false;
    }
  }
  return true;
}

bool _sameJsonValue(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map<String, Object?> && b is Map<String, Object?>) {
    return _sameMap(a, b);
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_sameJsonValue(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
