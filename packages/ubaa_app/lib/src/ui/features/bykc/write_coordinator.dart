import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/feature_feed_controller.dart';
import '../../common/paged_results.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/feedback.dart';

/// 博雅选退课写操作与分页复核协调器，独立于导航层运行。
class BykcWriteCoordinator {
  static const _invalidatedError = UiError(
    code: UbaaErrorCode.operationConflict,
    title: '列表需要更新',
    message: '请刷新后重试。',
    retryable: true,
  );

  FeatureFeedController? _activeFeed;
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    _activeFeed?.cancelExternalWrite();
    _activeFeed = null;
  }

  Future<void> run({
    required BuildContext context,
    required WriteOperation operation,
    required int courseId,
    required bool writeBusy,
    required bool writesEnabled,
    required Future<ActionResult> Function(WriteOperation, int)? execute,
    required Future<void> Function(FeatureQuery)? onQuery,
    required FeatureFeedController? feed,
    required FeatureSnapshot Function() readSnapshot,
    required ValueChanged<(WriteOperation, int)?> setActive,
    required bool Function() isAlive,
  }) async {
    if (writeBusy ||
        !writesEnabled ||
        execute == null ||
        courseId <= 0 ||
        !const {
          WriteOperation.bykcSelectCourse,
          WriteOperation.bykcDeselectCourse,
        }.contains(operation)) {
      return;
    }
    if (operation == WriteOperation.bykcDeselectCourse &&
        !await uiConfirmIrreversible(
          context,
          title: '退选这门课程？',
          message: '退选后名额可能被他人选走，无法保证再次选上。',
          action: '确认退选',
          danger: true,
        )) {
      return;
    }
    if (!isAlive() || !context.mounted) return;
    _cancelled = false;
    _activeFeed = feed;
    var attempted = false;
    ActionResult? result;
    String? failure;
    Object? failureDetails;
    setActive((operation, courseId));
    feed?.beginExternalWrite();
    try {
      attempted = true;
      result = await execute(operation, courseId);
    } on Object catch (error) {
      if (isAlive()) {
        failure = UbaaFeedback.writeFailure(error, '提交失败，请刷新后重试', attempted);
        failureDetails = error;
      }
    } finally {
      try {
        if (isAlive()) {
          final shouldRefresh =
              attempted &&
              (result?.success == true ||
                  failureDetails is UiError &&
                      failureDetails.action == UiErrorAction.verify);
          final refreshed = await _finishRefresh(
            feed: feed,
            courseId: courseId,
            refresh: shouldRefresh,
            onQuery: onQuery,
            readSnapshot: readSnapshot,
            isAlive: isAlive,
          );
          if (isAlive() && context.mounted) {
            if (failure != null) {
              UbaaFeedback.showWarning(context, failure, failureDetails);
            } else if (result != null) {
              final label = operation == WriteOperation.bykcSelectCourse
                  ? '选课'
                  : '退选';
              UbaaFeedback.show(
                context,
                result.success
                    ? (refreshed ? '$label成功' : '$label成功，列表暂未更新')
                    : result.message,
                error: result.issue,
                kind: result.success && refreshed
                    ? UbaaFeedbackKind.success
                    : result.success
                    ? UbaaFeedbackKind.warning
                    : UbaaFeedbackKind.error,
              );
            }
          }
        }
      } on Object {
        if (isAlive() && context.mounted) {
          UbaaFeedback.show(
            context,
            '列表暂未更新，请刷新后查看',
            kind: UbaaFeedbackKind.warning,
          );
        }
      } finally {
        feed?.endExternalWrite();
        if (identical(_activeFeed, feed)) _activeFeed = null;
        if (isAlive()) setActive(null);
      }
    }
  }

  Future<bool> _finishRefresh({
    required FeatureFeedController? feed,
    required int courseId,
    required bool refresh,
    required Future<void> Function(FeatureQuery)? onQuery,
    required FeatureSnapshot Function() readSnapshot,
    required bool Function() isAlive,
  }) async {
    if (!isAlive() || feed == null || _cancelled) return false;
    if (!refresh || onQuery == null) return true;
    final old = feed.snapshot;
    final paged = PagedResults.supports(old.feature, feed.query);
    final loadedPage = old.pagination?.page ?? 1;
    final lastPage = paged
        ? _targetRefreshPage(old, courseId, loadedPage)
        : loadedPage;
    var query = feed.query ?? const FeatureQuery();
    if (paged) {
      query = query.copyWith(page: PagedResults.firstPage(old.feature));
    }
    feed.resetFeed(preservePosition: true);
    try {
      while (true) {
        if (!isAlive() || _cancelled) return false;
        feed.expectRefreshQuery(query);
        await onQuery(query);
        final result = await feed.waitForRefreshSnapshot(query, readSnapshot);
        if (!isAlive() || _cancelled) return false;
        if (result == null ||
            result.error != null ||
            (paged &&
                result.status == FeatureLoadStatus.success &&
                result.pagination?.page != query.page) ||
            !const {
              FeatureLoadStatus.success,
              FeatureLoadStatus.empty,
            }.contains(result.status)) {
          feed.failRefresh(result?.error ?? _invalidatedError, query: query);
          await WidgetsBinding.instance.endOfFrame;
          return false;
        }
        final next = feed.feed.accept(result, query);
        final nextQuery = paged && (result.pagination?.page ?? 1) < lastPage
            ? feed.feed.begin(next, query)
            : null;
        if (nextQuery != null) {
          query = nextQuery;
          continue;
        }
        feed.applyRefreshSnapshot(next, query);
        await WidgetsBinding.instance.endOfFrame;
        return true;
      }
    } on Object catch (error) {
      if (isAlive() && !_cancelled) {
        feed.failRefresh(
          error is UiError ? error : _invalidatedError,
          query: query,
        );
        await WidgetsBinding.instance.endOfFrame;
      }
      return false;
    }
  }

  /// 只重刷到目标课程所在页，避免自动翻页越过大量已结束课程后选退课串行重拉十几页。
  static int _targetRefreshPage(
    FeatureSnapshot snapshot,
    int courseId,
    int loadedPage,
  ) {
    final pageSize = snapshot.pagination?.size ?? 0;
    if (pageSize <= 0 || loadedPage <= 1) return loadedPage;
    final index = snapshot.details.indexWhere((detail) {
      final value = detail.presentation;
      return value is BykcCoursePresentation && value.id == courseId;
    });
    if (index < 0) return loadedPage;
    final page = (index ~/ pageSize) + 1;
    return page.clamp(1, loadedPage);
  }
}
