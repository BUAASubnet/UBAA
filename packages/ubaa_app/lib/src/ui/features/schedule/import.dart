import '../../shared/feedback.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/state_panel.dart';
import '../../theme.dart';

/// 正常同步不占用课表空间，仅在失败时提供恢复入口。
class ScheduleRefreshError extends StatelessWidget {
  const ScheduleRefreshError({
    required this.term,
    required this.state,
    required this.onRefresh,
  });
  final String term;
  final ScheduleImportState? state;
  final Future<void> Function(String) onRefresh;

  Future<void> _retry(BuildContext context) async {
    try {
      await onRefresh(term);
    } on Object catch (error) {
      if (context.mounted) {
        UbaaFeedback.showError(
          context,
          error is UiError ? error.message : '刷新失败，请稍后重试',
          error,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (state?.status != ScheduleImportStatus.failed) {
      return const SizedBox.shrink();
    }
    final message = state?.progress?.saveFailure == CacheError.capacity
        ? '设备空间不足，请清理后重试'
        : '课表刷新失败，请重试';
    return Padding(
      padding: UbaaTheme.pageInsets(context, top: 4, bottom: 4),
      child: UiInlineRetry(
        message: message,
        error: state?.error,
        onRetry: () => _retry(context),
      ),
    );
  }
}
