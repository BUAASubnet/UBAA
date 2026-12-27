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
    this.update,
  });
  final AppServiceView view;
  final Future<void> Function(bool enabled) onTelemetryChanged;
  final AppUpdateControls? update;
}

/// 设置页的产品改进统计开关与自动预下载更新开关。
class AppServiceSettings extends StatelessWidget {
  const AppServiceSettings({super.key, required this.controls});
  final AppServiceControls controls;

  AppServiceView get _view => controls.view;
  bool get _agreed => _view.consent == AppServiceConsent.agreed;

  @override
  Widget build(BuildContext context) {
    final erasing = _view.erase == AppServiceEraseStatus.running;
    final telemetryTile = SwitchListTile(
      key: const ValueKey('settings-product-telemetry'),
      secondary: const Icon(Icons.insights_outlined),
      title: const Text('产品改进统计'),
      subtitle: const Text('上传功能使用与错误统计以帮助改进产品（详见隐私政策）'),
      value: _agreed && _view.telemetryAllowed && _view.telemetryEnabled,
      onChanged: _agreed && _view.telemetryAllowed && !erasing
          ? (value) => unawaited(_setTelemetry(context, value))
          : null,
    );
    final update = controls.update;
    if (update == null) return telemetryTile;
    return ListenableBuilder(
      listenable: update.listenable,
      builder: (context, _) {
        final snapshot = update.state;
        if (!snapshot.supportsDirectUpdate) return telemetryTile;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            telemetryTile,
            const Divider(height: 1),
            SwitchListTile(
              key: const ValueKey('settings-auto-prefetch-update'),
              secondary: const Icon(Icons.system_update_alt_outlined),
              title: const Text('Wi-Fi 下自动准备更新'),
              subtitle: const Text('连接非计费 Wi-Fi 时自动下载新版本安装包，以便随时快速安装'),
              value: snapshot.autoPrefetchOnWifi,
              onChanged: (value) => unawaited(_setAutoPrefetch(context, value)),
            ),
          ],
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
