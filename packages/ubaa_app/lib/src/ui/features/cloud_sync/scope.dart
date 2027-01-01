import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/services/cloud_sync.dart';

import 'page.dart';

/// 向子树提供当前账号的 [CloudSyncService] 与可选的云盘目录跳转回调。
class CloudSyncScope extends InheritedWidget {
  const CloudSyncScope({
    super.key,
    required this.service,
    this.bhpanService,
    this.onOpenBhpanFolder,
    required super.child,
  });

  final CloudSyncService? service;
  final BhpanService? bhpanService;
  final VoidCallback? onOpenBhpanFolder;

  static CloudSyncScope? maybeScopeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CloudSyncScope>();

  static CloudSyncService? maybeOf(BuildContext context) =>
      maybeScopeOf(context)?.service;

  /// 推入统一云端同步中心页。
  static Future<void> openPage(
    BuildContext context, {
    CloudSyncService? service,
    BhpanService? bhpanService,
    VoidCallback? onOpenBhpanFolder,
  }) {
    final scope = maybeScopeOf(context);
    final resolved = service ?? scope?.service;
    if (resolved == null) return Future<void>.value();
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => CloudSyncPage(
          service: resolved,
          bhpanService: bhpanService ?? scope?.bhpanService,
          onOpenBhpanFolder: onOpenBhpanFolder ?? scope?.onOpenBhpanFolder,
        ),
      ),
    );
  }

  @override
  bool updateShouldNotify(CloudSyncScope oldWidget) =>
      !identical(oldWidget.service, service) ||
      !identical(oldWidget.bhpanService, bhpanService) ||
      oldWidget.onOpenBhpanFolder != onOpenBhpanFolder;
}
