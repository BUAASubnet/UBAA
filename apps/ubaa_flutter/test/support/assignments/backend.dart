import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../synthetic_bridge.dart';

part 'data.dart';

/// 仅供原生测试的合成数据，不访问FRB、网络或真实账号。
class CourseworkBackend extends SyntheticBridgeBackend {
  CourseworkBackend({this.state = 'normal'}) {
    signedIn = false;
  }

  final String state;
  final reads = <(FeatureId, FeatureQuery)>[];
  final _defaultReads = <bool>[];
  final preparedSignin = <String>[];
  final preparedEvaluation = <List<EvaluationSubmitTarget>>[];
  final discarded = <String>[];
  bool _holdNext = false;
  Completer<void>? _pendingRead;
  void holdNextRead() {
    _holdNext = true;
  }

  void releaseRead() {
    final pending = _pendingRead;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  bool get hasPendingRead => _pendingRead != null && !_pendingRead!.isCompleted;

  @override
  Future<UserSummary?> userInfo() async => signedIn
      ? const UserSummary(username: 'coursework-fixture', displayName: '合成作业同学')
      : null;

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) =>
      _read(feature, const FeatureQuery(), defaultRead: true);

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) => _read(feature, query);

  Future<FeatureResult> _read(
    FeatureId feature,
    FeatureQuery query, {
    bool defaultRead = false,
  }) async {
    if (!signedIn) {
      throw const BackendException(UbaaErrorCode.authenticationRequired);
    }
    var count = 0;
    for (var i = 0; i < reads.length; i++) {
      if (_defaultReads[i] == defaultRead &&
          reads[i].$1 == feature &&
          reads[i].$2.hasSameParameters(query)) {
        count++;
      }
    }
    reads.add((
      feature,
      query.copyWith(judgeKeys: List.unmodifiable(query.judgeKeys)),
    ));
    _defaultReads.add(defaultRead);
    if (state == 'loading' && _holdNext) {
      _holdNext = false;
      final gate = Completer<void>();
      _pendingRead = gate;
      await gate.future;
      if (identical(_pendingRead, gate)) _pendingRead = null;
    }
    if ((state == 'first-error' && count == 0) ||
        (state == 'stale' && count > 0)) {
      throw const BackendException(UbaaErrorCode.networkError);
    }
    return _courseworkData(this, feature, query);
  }

  @override
  Future<SigninScanHandle> handlePrepareSigninScan() async {
    preparedSignin.add('1');
    return FakeSigninScanHandle(
      onCommit: (_) async => throw StateError('本测试不允许提交写入'),
    );
  }

  @override
  Future<ActionResult> handleEvaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) async {
    preparedEvaluation.add(List.unmodifiable(targets));
    commitCalls++;
    throw StateError('本测试不允许提交写入');
  }
}
