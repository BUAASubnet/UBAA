import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../shared/feedback.dart';
import '../../theme.dart' show UbaaTheme;

class AgendaSyncStatusCard extends StatelessWidget {
  const AgendaSyncStatusCard({
    super.key,
    required this.service,
    required this.now,
    required this.boundary,
    required this.isCurrent,
    this.prepareSync,
  });
  final AgendaService service;
  final AgendaTime now;
  final Widget Function(Widget) boundary;
  final bool Function() isCurrent;
  final AgendaSyncPrepare? prepareSync;
  Future<void> _run(BuildContext context, AgendaSyncAction action) async {
    if (!isCurrent()) return;
    final AgendaSyncJob job;
    try {
      job = (prepareSync ?? service.prepareSync)(action, now);
    } on Object catch (error) {
      final failure = error is AgendaException ? error.failure : null;
      UbaaFeedback.show(context, switch (failure) {
        AgendaFailure.unavailable => '正在同步，请稍后再试',
        AgendaFailure.superseded => '网络已切换，请刷新后再试',
        _ => '同步失败，请稍后重试',
      }, kind: UbaaFeedbackKind.warning);
      return;
    }
    if (action == AgendaSyncAction.createConfirmed) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => boundary(
          AlertDialog(
            title: Text(service.syncEnabled ? '创建云端日程' : '启用云端同步'),
            content: const Text('把你添加的日程、备注和完成状态保存到云盘，换设备也能看到。之后会自动同步。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(service.syncEnabled ? '确认创建' : '确认启用'),
              ),
            ],
          ),
        ),
      );
      if (confirmed != true || !context.mounted || !isCurrent()) return;
    }
    try {
      await job();
    } on Object {
      /* 服务保留失败状态，供当前账号的状态卡展示。 */
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<AgendaSyncState>(
    stream: service.syncUpdates,
    initialData: service.syncState,
    builder: (context, snapshot) {
      final state = snapshot.data ?? service.syncState;
      final report = state.report;
      final status = report?.status;
      final enable =
          !service.syncEnabled && status != AgendaSyncStatus.outcomeUnknown;
      final count = state.localPendingCount ?? report?.pendingCount ?? 0;
      final mayCreate = status == AgendaSyncStatus.needsCreation;
      final refresh =
          state.error != null ||
          status == AgendaSyncStatus.locationUnknown ||
          status == AgendaSyncStatus.unverified ||
          status == AgendaSyncStatus.failed ||
          status == AgendaSyncStatus.outcomeUnknown;
      final create = (enable || mayCreate) && !refresh;
      final text = state.running
          ? '正在同步日程'
          : state.error != null
          ? count > 0
                ? '同步未完成，$count 条修改未同步'
                : '同步未完成'
          : !service.syncEnabled && !refresh
          ? count > 0
                ? '$count 条修改未同步'
                : '未开启云端同步'
          : switch (status) {
              AgendaSyncStatus.upToDate =>
                count > 0 ? '$count 条修改待同步' : '日程已同步',
              AgendaSyncStatus.pending => '$count 条修改待同步',
              AgendaSyncStatus.needsCreation => '还没有云端日程，$count 条修改未同步',
              AgendaSyncStatus.locationUnknown => '尚未确认云端日程位置',
              AgendaSyncStatus.unverified => '云端暂时无法同步，$count 条修改未同步',
              AgendaSyncStatus.failed => '同步失败，$count 条修改未同步',
              AgendaSyncStatus.conflict => '云端日程已更新，$count 条修改待同步',
              AgendaSyncStatus.outcomeUnknown => '上次同步结果未知，$count 条修改未同步',
              null => service.syncEnabled ? '日程云端同步' : '未开启云端同步',
            };
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final ok =
          status == AgendaSyncStatus.upToDate &&
          count == 0 &&
          service.syncEnabled &&
          state.error == null;
      final warn =
          state.error != null ||
          status == AgendaSyncStatus.failed ||
          status == AgendaSyncStatus.conflict ||
          status == AgendaSyncStatus.outcomeUnknown ||
          status == AgendaSyncStatus.locationUnknown ||
          status == AgendaSyncStatus.unverified;
      final Color tone = ok
          ? UbaaTheme.success(colors)
          : warn
          ? UbaaTheme.warning(colors)
          : service.syncEnabled
          ? colors.primary
          : colors.onSurfaceVariant;
      final IconData icon = state.running
          ? Icons.sync
          : ok
          ? Icons.cloud_done_rounded
          : warn
          ? Icons.cloud_sync_outlined
          : service.syncEnabled
          ? Icons.cloud_upload_outlined
          : Icons.cloud_off_outlined;
      final hint = state.running
          ? _runningHint(state.phase)
          : ok
          ? '你添加的日程、备注和完成状态已保存到云盘'
          : state.error != null
          ? _failureHint(state.error!)
          : status == AgendaSyncStatus.unverified
          ? '当前连接方式不支持云盘同步，请切换为直连后刷新'
          : status == AgendaSyncStatus.locationUnknown
          ? '刷新以确认云端目录，本机修改仍然保留'
          : status == AgendaSyncStatus.outcomeUnknown
          ? '刷新以核对上次结果，本机修改仍然保留'
          : enable
          ? '保存到云盘，换设备也能看到'
          : warn
          ? '修改不会丢失，可稍后重试'
          : '修改后会自动同步，也可立即同步';
      final label = refresh
          ? '刷新'
          : enable
          ? '启用云端同步'
          : create
          ? '创建云端日程'
          : '同步';
      final onPressed = state.running
          ? null
          : () => _run(
              context,
              create
                  ? AgendaSyncAction.createConfirmed
                  : refresh
                  ? AgendaSyncAction.pull
                  : AgendaSyncAction.push,
            );
      return Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        decoration: BoxDecoration(
          color: Color.alphaBlend(
            tone.withValues(alpha: .08),
            colors.surfaceContainerLow,
          ),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: tone.withValues(alpha: .15),
                shape: BoxShape.circle,
              ),
              child: state.running
                  ? Padding(
                      padding: const EdgeInsets.all(10),
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: tone,
                      ),
                    )
                  : Icon(icon, color: tone, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    text,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hint,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            enable || create
                ? FilledButton(onPressed: onPressed, child: Text(label))
                : FilledButton.tonal(onPressed: onPressed, child: Text(label)),
          ],
        ),
      );
    },
  );

  static String _runningHint(AgendaSyncPhase? phase) => switch (phase) {
    AgendaSyncPhase.recovering => '正在恢复登录状态',
    AgendaSyncPhase.connecting => '正在连接云盘',
    AgendaSyncPhase.locating => '正在检查云端目录',
    AgendaSyncPhase.creatingDirectory => '正在创建云端目录',
    AgendaSyncPhase.downloading => '正在读取云端日程',
    AgendaSyncPhase.uploading => '正在上传本机日程',
    AgendaSyncPhase.verifying => '正在核对同步结果',
    AgendaSyncPhase.idle || null => '正在同步到云盘',
  };

  static String _failureHint(Object error) => switch (error) {
    UiError() => error.message,
    AgendaException(failure: AgendaFailure.busy) => '本机日程正在使用，请稍后重试',
    AgendaException(failure: AgendaFailure.superseded) => '登录状态或网络已变化，请刷新后再试',
    AgendaException(
      failure: AgendaFailure.corrupt || AgendaFailure.unsupportedVersion,
    ) =>
      '日程数据无法读取，请保留本机数据并分享诊断信息',
    _ => '同步未完成，本机修改仍然保留，请刷新后再试',
  };
}
