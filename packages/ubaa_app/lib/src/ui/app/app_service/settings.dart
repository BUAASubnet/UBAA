import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../shared/feedback.dart';
import 'update_controls.dart';

/// 设置页应用服务条目需要的状态与操作，由宿主从控制器装配。
///
/// 各操作完成时控制器已经持久化结果；失败时抛出，界面只提示，不自行改动状态。
final class AppServiceControls {
  const AppServiceControls({
    required this.view,
    required this.onTelemetryChanged,
    this.onEraseTelemetry,
    this.update,
  });
  final AppServiceView view;
  final Future<void> Function(bool enabled) onTelemetryChanged;
  final Future<AppServiceEraseOutcome> Function()? onEraseTelemetry;
  final AppUpdateControls? update;
}

/// 设置页的产品改进统计开关、删除已上报统计数据入口与自动预下载更新开关。
class AppServiceSettings extends StatelessWidget {
  const AppServiceSettings({super.key, required this.controls});
  final AppServiceControls controls;

  AppServiceView get _view => controls.view;
  bool get _agreed => _view.consent == AppServiceConsent.agreed;

  @override
  Widget build(BuildContext context) {
    final erasing = _view.erase == AppServiceEraseStatus.running;
    final pendingErase = _view.erase == AppServiceEraseStatus.pending;
    final showErase =
        controls.onEraseTelemetry != null &&
        (_view.canErase || pendingErase || erasing);
    final telemetryTile = SwitchListTile(
      key: const ValueKey('settings-product-telemetry'),
      secondary: const Icon(Icons.insights_outlined),
      title: const Text('产品改进统计'),
      subtitle: Text(
        pendingErase ? '删除请求完成前暂停统计' : '上报功能使用与错误统计以帮助改进产品（详见隐私政策）',
      ),
      value: _agreed && _view.telemetryAllowed && _view.telemetryEnabled,
      onChanged: _agreed && _view.telemetryAllowed && !erasing && !pendingErase
          ? (value) => unawaited(_setTelemetry(context, value))
          : null,
    );
    final eraseTile = showErase
        ? ListTile(
            key: const ValueKey('settings-erase-telemetry'),
            enabled: !erasing,
            leading: Icon(
              Icons.delete_outline_rounded,
              color: erasing
                  ? null
                  : Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            title: const Text('删除已上报的统计数据'),
            subtitle: Text(
              erasing
                  ? '正在提交删除请求…'
                  : pendingErase
                  ? '删除请求待发送，点击可立即重试'
                  : '清除本设备已上报的统计明细并重置匿名安装标识',
            ),
            trailing: erasing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.chevron_right_rounded),
            onTap: erasing ? null : () => unawaited(_confirmErase(context)),
          )
        : null;
    final update = controls.update;
    Widget assemble({Widget? updateTile}) {
      final children = <Widget>[
        telemetryTile,
        if (eraseTile != null) ...[const Divider(height: 1), eraseTile],
        if (updateTile != null) ...[const Divider(height: 1), updateTile],
      ];
      return children.length == 1
          ? children.single
          : Column(mainAxisSize: MainAxisSize.min, children: children);
    }

    if (update == null) return assemble();
    return ListenableBuilder(
      listenable: update.listenable,
      builder: (context, _) {
        final snapshot = update.state;
        if (!snapshot.supportsDirectUpdate) return assemble();
        return assemble(
          updateTile: SwitchListTile(
            key: const ValueKey('settings-auto-prefetch-update'),
            secondary: const Icon(Icons.system_update_alt_outlined),
            title: const Text('Wi-Fi 下自动准备更新'),
            subtitle: const Text('连接非计费 Wi-Fi 时自动下载新版本安装包，以便随时快速安装'),
            value: snapshot.autoPrefetchOnWifi,
            onChanged: (value) => unawaited(_setAutoPrefetch(context, value)),
          ),
        );
      },
    );
  }

  Future<void> _setTelemetry(BuildContext context, bool value) async {
    try {
      await controls.onTelemetryChanged(value);
    } on Object catch (error) {
      if (context.mounted) {
        UbaaFeedback.showError(context, '统计设置未能保存，请重试', error);
      }
    }
  }

  Future<void> _confirmErase(BuildContext context) async {
    final erase = controls.onEraseTelemetry;
    if (erase == null) return;
    final pending = _view.erase == AppServiceEraseStatus.pending;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除已上报的统计数据'),
        content: Text(
          pending
              ? '将重试清除本设备已上报的统计明细并重置匿名安装标识，不影响本地账号与业务数据。'
                    '无法立即完成时将在下次启动或同步时自动重试。'
                    '近 30 天匿名分钟计数不含设备标识，无法按设备回溯删除。'
              : '将清除本设备已上报的统计明细并重置匿名安装标识，不影响本地账号与业务数据。'
                    '无法立即完成时将在下次启动或同步时自动重试。'
                    '近 30 天匿名分钟计数不含设备标识，无法按设备回溯删除。是否继续？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('confirm-erase-telemetry'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(pending ? '立即重试' : '确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      final outcome = await erase();
      if (!context.mounted) return;
      switch (outcome) {
        case AppServiceEraseOutcome.succeeded:
          UbaaFeedback.show(
            context,
            '已删除本设备已上报的统计数据',
            kind: UbaaFeedbackKind.success,
          );
        case AppServiceEraseOutcome.pending:
          UbaaFeedback.show(
            context,
            '删除请求待发送，无法立即完成时将在下次启动或同步时自动重试',
            kind: UbaaFeedbackKind.info,
          );
        case AppServiceEraseOutcome.unavailable:
          UbaaFeedback.show(
            context,
            '当前无法删除统计数据，请稍后重试',
            kind: UbaaFeedbackKind.warning,
          );
      }
    } on Object catch (error) {
      if (context.mounted) {
        UbaaFeedback.showError(context, '删除请求未能提交，请重试', error);
      }
    }
  }

  Future<void> _setAutoPrefetch(BuildContext context, bool value) async {
    final update = controls.update;
    if (update == null) return;
    try {
      await update.onSetAutoPrefetchOnWifi(value);
    } on Object catch (error) {
      if (context.mounted) {
        UbaaFeedback.showError(context, '更新设置未能保存，请重试', error);
      }
    }
  }
}
