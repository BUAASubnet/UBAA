import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/shared/transfer_progress.dart'
    show TransferProgressTracker;

class _FakeTask implements BhpanTransferTask {
  _FakeTask({this.pending});

  Completer<BhpanTransferProgress>? pending;
  int reads = 0;
  bool cancelled = false;

  @override
  void cancel() => cancelled = true;

  @override
  void dispose() {}

  @override
  Future<BhpanTransferProgress> progress() {
    reads++;
    if (pending case final completer?) return completer.future;
    return Future.value(
      const BhpanTransferProgress(
        phase: BhpanTransferPhase.downloading,
        bytes: 32,
        total: 100,
      ),
    );
  }
}

void main() {
  test('complete 立即停表且拦截在途 poll 覆写终态', () async {
    final pending = Completer<BhpanTransferProgress>();
    final task = _FakeTask(pending: pending);
    final tracker = TransferProgressTracker();
    addTearDown(tracker.dispose);

    tracker.start(task, label: 'demo.zip');
    final inFlight = tracker.poll(task);
    expect(task.reads, 1);

    const terminal = BhpanTransferProgress(
      phase: BhpanTransferPhase.completed,
      bytes: 100,
      total: 100,
    );
    tracker.complete(terminal, expected: task);
    expect(tracker.progress, terminal);

    pending.complete(
      const BhpanTransferProgress(
        phase: BhpanTransferPhase.downloading,
        bytes: 50,
        total: 100,
      ),
    );
    await inFlight;
    expect(tracker.progress, terminal);

    // 确认 150ms 定时器已被取消，不再触发后续轮询。
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(task.reads, 1);
  });

  test('finish 无论 clear 与否都释放 task，且自动隐藏受 epoch 守卫', () async {
    final first = _FakeTask();
    final second = _FakeTask();
    final tracker = TransferProgressTracker();
    addTearDown(tracker.dispose);

    tracker.start(first, label: 'a.zip');
    tracker.complete(
      const BhpanTransferProgress(
        phase: BhpanTransferPhase.completed,
        bytes: 10,
        total: 10,
      ),
      expected: first,
    );
    tracker.finish(first, autoHideAfter: const Duration(milliseconds: 60));
    expect(tracker.task, isNull);
    expect(tracker.progress?.phase, BhpanTransferPhase.completed);

    // 在自动隐藏到期前启动新任务，旧定时器不得清空新任务进度。
    tracker.start(
      second,
      label: 'b.zip',
      initial: const BhpanTransferProgress(
        phase: BhpanTransferPhase.downloading,
        bytes: 1,
        total: 10,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 90));
    expect(tracker.task, same(second));
    expect(tracker.progress?.phase, BhpanTransferPhase.downloading);

    tracker.finish(second, clear: true);
    expect(tracker.task, isNull);
    expect(tracker.progress, isNull);
  });
}
