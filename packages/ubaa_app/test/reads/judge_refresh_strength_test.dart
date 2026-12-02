import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/recovery.dart' as support;
import 'progressive_test.dart' show until;

void main() {
  test('退出后取消等待中的主动核验，不启动后续学校读取', () async {
    final backend = _Backend();
    final controller = AppController(backend: backend);
    await controller.initialize();
    backend.gated = true;
    final automatic = controller.internalAutomaticSchoolAction(
      () => controller.internalRefreshHome(only: [FeatureId.judge]),
    );
    await until(() => backend.tasks.singleOrNull?.waiting == true);
    final manual = controller.refreshHome(only: [FeatureId.judge]);
    controller.dispose();
    await Future.wait([automatic, manual]);
    expect(backend.queries.length, 1);
    expect(backend.tasks.single.cancelled, isTrue);
  });

  test('主动核验立即取消自动计划，并发主动调用等待同一强刷新', () async {
    final backend = _Backend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    backend.gated = true;
    final automatic = controller.internalAutomaticSchoolAction(
      () => controller.internalRefreshHome(only: [FeatureId.judge]),
    );
    await until(() => backend.tasks.singleOrNull?.waiting == true);
    final oldTask = backend.tasks.single;
    final before = controller.homeSnapshots[FeatureId.judge]!;
    expect(before.details.single.title, '已展示的作业');
    expect(before.evidence, isNotNull);
    var completed = 0;
    final first = controller
        .refreshHome(only: [FeatureId.judge])
        .then((_) => completed++);
    final second = controller
        .refreshHome(only: [FeatureId.judge])
        .then((_) => completed++);
    expect(backend.queries.first?.refreshActiveDetails ?? false, isFalse);
    expect(oldTask.cancelled, isTrue);
    await until(() => backend.tasks.length == 2 && backend.tasks.last.waiting);
    await automatic;
    expect(backend.queries.last!.refreshActiveDetails, isTrue);
    expect(backend.queries.last!.refreshIndices, isTrue);
    expect(completed, 0);
    final during = controller.homeSnapshots[FeatureId.judge]!;
    expect(during.details.single.title, before.details.single.title);
    expect(during.evidence, before.evidence);
    expect(during.error, isNull);
    backend.tasks.last.finish();
    await Future.wait([first, second]);
    expect(completed, 2);
    expect(backend.queries.length, 2);
    expect(controller.homeSnapshots[FeatureId.judge]!.error, isNull);
  });

  for (final query in [
    const FeatureQuery(refreshActiveDetails: true),
    const FeatureQuery(fullRefresh: true),
  ]) {
    test('显式希冀查询提升核验强度时保留同目标内容：全量=${query.fullRefresh}', () async {
      final backend = _Backend();
      final controller = AppController(backend: backend);
      addTearDown(controller.dispose);
      await controller.initialize();
      backend.gated = true;
      final automatic = controller.internalAutomaticSchoolAction(
        () => controller.internalRefreshFeatureQuery(
          FeatureId.judge,
          const FeatureQuery(),
        ),
      );
      await until(() => backend.tasks.singleOrNull?.waiting == true);
      final before = controller.snapshots[FeatureId.judge]!;
      expect(before.details.single.title, '已展示的作业');
      expect(before.evidence, isNotNull);
      final manual = controller.refreshFeatureQuery(FeatureId.judge, query);
      expect(backend.tasks.first.cancelled, isTrue);
      await until(
        () => backend.tasks.length == 2 && backend.tasks.last.waiting,
      );
      await automatic;
      final during = controller.snapshots[FeatureId.judge]!;
      expect(during.details.single.title, before.details.single.title);
      expect(during.evidence, before.evidence);
      expect(during.error, isNull);
      expect(during.readContext!.hasSameQuery(query), isTrue);
      expect(backend.queries.last!.refreshActiveDetails, isTrue);
      expect(backend.queries.last!.fullRefresh, query.fullRefresh);
      backend.tasks.last.finish();
      await manual;
    });
  }
}

class _Backend extends support.FakeRecoveryBackend
    implements
        ProgressiveReadBackend,
        ConcurrentReadBackend,
        FeatureQueryBackend {
  bool gated = false;
  final queries = <FeatureQuery?>[];
  final tasks = <_Task>[];

  @override
  Future<FeatureReadTask?> beginFeatureRead(
    FeatureId feature,
    FeatureQuery? query,
  ) async {
    if (!gated || feature != FeatureId.judge) return null;
    final task = _Task(publishFirst: queries.isEmpty);
    queries.add(query);
    tasks.add(task);
    return task;
  }

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async => const FeatureResult.empty();
}

class _Task implements FeatureReadTask {
  _Task({required this.publishFirst});
  final bool publishFirst;
  final _gate = Completer<void>();
  bool cancelled = false;
  bool waiting = false;

  void finish() => _gate.complete();

  @override
  Future<FeatureReadBatch> next() async {
    if (publishFirst && !waiting && !_published) {
      _published = true;
      return FeatureReadBatch(
        FeatureResult.success(
          details: const [FeatureDetail(title: '已展示的作业')],
          evidence: DataEvidence(
            accountId: 'synthetic',
            origin: DataOrigin.online,
            fetchedAt: DateTime.utc(2026, 11, 1),
            complete: false,
            savedForOffline: true,
          ),
        ),
        finished: false,
      );
    }
    waiting = true;
    await _gate.future;
    if (cancelled) {
      throw const BackendException(UbaaErrorCode.operationConflict);
    }
    return const FeatureReadBatch(FeatureResult.empty(), finished: true);
  }

  bool _published = false;

  @override
  void cancel() {
    cancelled = true;
    if (!_gate.isCompleted) _gate.complete();
  }
}
