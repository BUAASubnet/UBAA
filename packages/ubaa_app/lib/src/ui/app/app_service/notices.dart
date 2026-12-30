import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/error_card.dart' show uiErrorDetailsAction;
import 'update_controls.dart';

final _changelogUrl = Uri.parse('https://www.ubaa.top/changelog/');
final _downloadPageUrl = Uri.parse('https://www.ubaa.top/download');

/// 首页顶部的应用服务提示所需状态与操作，由宿主从控制器装配。
final class AppServiceNotices {
  const AppServiceNotices({
    this.update,
    this.updateControls,
    this.banners = const [],
    required this.onOpenUrl,
    this.onDismissUpdate,
    required this.onDismissAnnouncement,
    this.onOpenUpdateDialog,
  });

  /// 非同意状态或从未取得配置时为 null。
  final AppUpdateView? update;

  /// 全应用共享更新状态，用于首页实时展示下载进度与零等待安装条。
  final AppUpdateControls? updateControls;

  /// 只包含横幅级、未读且仍在有效期内的公告。
  final List<AppAnnouncement> banners;
  final Future<void> Function(Uri url) onOpenUrl;
  final Future<void> Function()? onDismissUpdate;
  final Future<void> Function(String id) onDismissAnnouncement;
  final Future<void> Function(BuildContext context, {bool requiredUpdate})?
  onOpenUpdateDialog;

  bool get isEmpty {
    final snapshot = updateControls?.state;
    final hasLiveUpdate =
        snapshot != null &&
        (snapshot.isReadyToInstall ||
            (snapshot.isDownloading && !snapshot.isBackgroundPrefetch));
    return banners.isEmpty &&
        !(update?.gateActive ?? false) &&
        !_showsAvailable(update) &&
        !hasLiveUpdate;
  }
}

bool _showsAvailable(AppUpdateView? update) =>
    update != null &&
    !update.gateActive &&
    update.status == AppUpdateStatus.updateAvailable &&
    update.latestVersion != null;

/// 首页顶部的更新与公告横幅；门控横幅不可关闭并排在最前。
class AppServiceNoticeList extends StatelessWidget {
  const AppServiceNoticeList({super.key, required this.notices});
  final AppServiceNotices notices;

  @override
  Widget build(BuildContext context) {
    final controls = notices.updateControls;
    if (controls == null) {
      return _buildList(context, null);
    }
    return ListenableBuilder(
      listenable: controls.listenable,
      builder: (context, _) => _buildList(context, controls.state),
    );
  }

  Widget _buildList(BuildContext context, AppUpdateUiSnapshot? live) {
    final update = live?.update ?? notices.update;
    final url = update?.url;
    final version = update?.latestVersion ?? live?.asset?.version;
    final items = <Widget>[
      if (update != null && update.gateActive)
        UpdateRequiredBanner(
          readyToInstall: live?.isReadyToInstall == true,
          onUpdate: notices.updateControls != null
              ? () => unawaited(_openDialog(context, requiredUpdate: true))
              : url == null
              ? null
              : () => unawaited(notices.onOpenUrl(url)),
        )
      else if (live != null && live.isReadyToInstall && version != null)
        UpdateReadyBanner(
          version: version,
          onInstall: () => unawaited(_openDialog(context, autoTrigger: true)),
          onOpen: () => unawaited(_openDialog(context)),
        )
      else if (live != null &&
          live.isDownloading &&
          !live.isBackgroundPrefetch &&
          version != null)
        UpdateDownloadingBanner(
          version: version,
          progress: live.progress,
          verifying: live.stage == AppUpdateUiStage.verifying,
          onOpen: () => unawaited(_openDialog(context)),
        )
      else if (_showsAvailable(update))
        UpdateAvailableBanner(
          version: update!.latestVersion!,
          urgent: (update.firstSeenAgeHours ?? 0) >= 72,
          onOpen: () => unawaited(_openReleaseNotes(context, update)),
        ),
      for (final announcement in notices.banners)
        AnnouncementBanner(
          announcement: announcement,
          onOpenLink: switch (announcement.linkUrl) {
            final link? => () => unawaited(notices.onOpenUrl(link)),
            null => null,
          },
          onDismiss: () =>
              unawaited(notices.onDismissAnnouncement(announcement.id)),
        ),
    ];
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final item in items) ...[item, const SizedBox(height: 12)],
      ],
    );
  }

  Future<void> _openDialog(
    BuildContext context, {
    bool requiredUpdate = false,
    bool autoTrigger = false,
  }) async {
    final controls = notices.updateControls;
    if (controls == null) return;
    if (autoTrigger && controls.state.isReadyToInstall) {
      unawaited(controls.onTriggerUpdate());
    }
    if (notices.onOpenUpdateDialog case final open?) {
      await open(context, requiredUpdate: requiredUpdate);
      return;
    }
    await uiShowUpdateDialog(
      context,
      controls: controls,
      requiredUpdate: requiredUpdate,
    );
  }

  Future<void> _openReleaseNotes(
    BuildContext context,
    AppUpdateView update,
  ) async {
    if (notices.updateControls != null) {
      await _openDialog(context);
      return;
    }
    final url = update.url;
    final go = await uiShowReleaseNotes(
      context,
      version: update.latestVersion!,
      notes: update.releaseNotes,
      canUpdate: url != null,
    );
    if (go && url != null) await notices.onOpenUrl(url);
  }
}

enum _NoticeTone { neutral, primary, error }

/// 首页顶部的应用服务提示：更新要求、就绪安装、新版本与公告横幅共用的外观。
class _HomeNotice extends StatelessWidget {
  const _HomeNotice({
    super.key,
    required this.icon,
    required this.title,
    this.body,
    this.footer,
    this.actions = const [],
    this.tone = _NoticeTone.neutral,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String? body;
  final Widget? footer;
  final List<Widget> actions;
  final _NoticeTone tone;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final (background, foreground) = switch (tone) {
      _NoticeTone.error => (colors.errorContainer, colors.onErrorContainer),
      _NoticeTone.primary => (
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
      _NoticeTone.neutral => (colors.surfaceContainerHigh, colors.onSurface),
    };
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w500,
            color: foreground,
          ),
        ),
        if (body case final body?) ...[
          const SizedBox(height: 4),
          Text(
            body,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(color: foreground),
          ),
        ],
        if (footer case final footer?) ...[const SizedBox(height: 8), footer],
      ],
    );
    final leading = Padding(
      padding: const EdgeInsets.only(top: 2, right: 10),
      child: Icon(icon, size: 20, color: foreground),
    );
    final layout = LayoutBuilder(
      // 宽窗口里按钮与文字同行，窄窗口或大字号时按钮另起一行靠右。
      builder: (context, constraints) =>
          actions.isNotEmpty &&
              constraints.maxWidth >= 560 &&
              MediaQuery.textScalerOf(context).scale(14) <= 16.8
          ? Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              child: Row(
                children: [
                  leading,
                  Expanded(child: text),
                  const SizedBox(width: 12),
                  ...actions,
                ],
              ),
            )
          : Padding(
              padding: EdgeInsets.fromLTRB(14, 12, 8, actions.isEmpty ? 12 : 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      leading,
                      Expanded(child: text),
                    ],
                  ),
                  if (actions.isNotEmpty)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Wrap(children: actions),
                    ),
                ],
              ),
            ),
    );
    final content = onTap == null
        ? layout
        : InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: layout,
          );
    return Material(
      color: background,
      borderRadius: BorderRadius.circular(12),
      child: tone == _NoticeTone.neutral
          ? content
          : TextButtonTheme(
              data: TextButtonThemeData(
                style: TextButton.styleFrom(foregroundColor: foreground),
              ),
              child: content,
            ),
    );
  }
}

/// 门控生效时的首页横幅：不可关闭，说明学校功能暂停、本机数据仍可查看。
class UpdateRequiredBanner extends StatelessWidget {
  const UpdateRequiredBanner({
    super.key,
    this.onUpdate,
    this.readyToInstall = false,
  });
  final VoidCallback? onUpdate;
  final bool readyToInstall;
  @override
  Widget build(BuildContext context) => _HomeNotice(
    key: const ValueKey('home-update-required'),
    icon: Icons.system_update_outlined,
    tone: _NoticeTone.error,
    title: readyToInstall ? '新版本已准备好，请立即安装' : '请更新 UBAA',
    body: '当前版本暂时无法访问学校服务，本机已保存的课表、日程和缓存内容仍可查看。',
    actions: [
      if (onUpdate != null)
        TextButton(
          onPressed: onUpdate,
          child: Text(readyToInstall ? '立即安装' : '立即更新'),
        ),
    ],
  );
}

/// 已预下载或下载校验完成时的零等待安装横幅。
class UpdateReadyBanner extends StatelessWidget {
  const UpdateReadyBanner({
    super.key,
    required this.version,
    this.onInstall,
    this.onOpen,
  });
  final String version;
  final VoidCallback? onInstall;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) => _HomeNotice(
    key: const ValueKey('home-update-ready'),
    icon: Icons.check_circle_outline,
    tone: _NoticeTone.primary,
    title: '新版本 $version 已准备好',
    onTap: onOpen,
    actions: [
      if (onInstall != null)
        TextButton(onPressed: onInstall, child: const Text('立即安装')),
    ],
  );
}

/// 收起下载弹窗后，在首页顶部持续展示下载进度。
class UpdateDownloadingBanner extends StatelessWidget {
  const UpdateDownloadingBanner({
    super.key,
    required this.version,
    required this.progress,
    required this.verifying,
    this.onOpen,
  });
  final String version;
  final double? progress;
  final bool verifying;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final percent = progress == null ? null : (progress! * 100).round();
    final title = verifying
        ? '正在校验 UBAA $version…'
        : percent == null
        ? '正在下载 UBAA $version…'
        : '正在下载 UBAA $version  $percent%';
    return _HomeNotice(
      key: const ValueKey('home-update-downloading'),
      icon: Icons.downloading_outlined,
      title: title,
      onTap: onOpen,
      footer: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: LinearProgressIndicator(value: progress, minHeight: 4),
      ),
      actions: [
        if (onOpen != null)
          TextButton(onPressed: onOpen, child: const Text('详情')),
      ],
    );
  }
}

/// 有新版本但不强制更新时的首页紧凑横幅（不提供永久忽略，保持高及时更新率）。
class UpdateAvailableBanner extends StatelessWidget {
  const UpdateAvailableBanner({
    super.key,
    required this.version,
    this.urgent = false,
    this.onOpen,
  });
  final String version;
  final bool urgent;
  final VoidCallback? onOpen;
  @override
  Widget build(BuildContext context) => _HomeNotice(
    key: const ValueKey('home-update-available'),
    icon: Icons.new_releases_outlined,
    tone: urgent ? _NoticeTone.primary : _NoticeTone.neutral,
    title: urgent ? '当前版本较旧，建议更新到 $version' : '发现新版本 $version',
    onTap: onOpen,
    actions: [
      if (onOpen != null)
        TextButton(onPressed: onOpen, child: const Text('立即更新')),
    ],
  );
}

/// 横幅级公告：可以关闭，关闭后记为已读。
class AnnouncementBanner extends StatelessWidget {
  const AnnouncementBanner({
    super.key,
    required this.announcement,
    this.onOpenLink,
    this.onDismiss,
  });
  final AppAnnouncement announcement;
  final VoidCallback? onOpenLink, onDismiss;
  @override
  Widget build(BuildContext context) => _HomeNotice(
    key: ValueKey('home-announcement-${announcement.id}'),
    icon: Icons.campaign_outlined,
    title: announcement.title,
    body: announcement.body,
    actions: [
      if (announcement.linkUrl != null && onOpenLink != null)
        TextButton(
          onPressed: onOpenLink,
          child: Text(announcement.linkText ?? '查看详情'),
        ),
      TextButton(onPressed: onDismiss, child: const Text('关闭')),
    ],
  );
}

/// 统一的应用内更新弹窗：在同一对话框内平滑切换版本说明、下载进度、校验、权限引导与安装就绪态。
Future<void> uiShowUpdateDialog(
  BuildContext context, {
  required AppUpdateControls controls,
  bool requiredUpdate = false,
}) => showDialog<void>(
  context: context,
  builder: (_) =>
      _UnifiedUpdateDialog(controls: controls, requiredUpdate: requiredUpdate),
);

class _UnifiedUpdateDialog extends StatefulWidget {
  const _UnifiedUpdateDialog({
    required this.controls,
    required this.requiredUpdate,
  });
  final AppUpdateControls controls;
  final bool requiredUpdate;

  @override
  State<_UnifiedUpdateDialog> createState() => _UnifiedUpdateDialogState();
}

class _UnifiedUpdateDialogState extends State<_UnifiedUpdateDialog> {
  String? _currentVersion;

  @override
  void initState() {
    super.initState();
    unawaited(_loadVersion());
  }

  Future<void> _loadVersion() async {
    final loader = widget.controls.loadCurrentVersion;
    if (loader == null) return;
    try {
      final value = await loader();
      if (mounted) setState(() => _currentVersion = value);
    } on Object {
      // 版本读取失败不影响更新主流程。
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controls.listenable,
    builder: (context, _) {
      final state = widget.controls.state;
      final isRequired =
          widget.requiredUpdate || state.update?.gateActive == true;
      final version = state.update?.latestVersion ?? state.asset?.version ?? '';
      return switch (state.stage) {
        AppUpdateUiStage.downloading || AppUpdateUiStage.verifying =>
          _downloadingDialog(context, state, version),
        AppUpdateUiStage.readyToInstall => _readyDialog(
          context,
          state,
          version,
          isRequired: isRequired,
        ),
        AppUpdateUiStage.awaitingPermission => _permissionDialog(context),
        AppUpdateUiStage.installing => _installingDialog(context),
        AppUpdateUiStage.installFailed => _installFailedDialog(
          context,
          state,
          isRequired: isRequired,
        ),
        _ => _availableDialog(context, state, version, isRequired: isRequired),
      };
    },
  );

  Widget _availableDialog(
    BuildContext context,
    AppUpdateUiSnapshot state,
    String version, {
    required bool isRequired,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final notes = state.update?.releaseNotes?.trim();
    final sizeText = state.asset == null
        ? null
        : formatByteSize(state.asset!.sizeBytes);
    final metaParts = <String>[
      if (_currentVersion != null && _currentVersion!.isNotEmpty)
        '当前 $_currentVersion',
      if (sizeText != null) sizeText,
    ];
    final fallbackUrl = state.update?.url ?? _downloadPageUrl;
    return AlertDialog(
      key: ValueKey(
        isRequired ? 'update-required-dialog' : 'update-available-dialog',
      ),
      icon: Icon(
        isRequired ? Icons.system_update_outlined : Icons.new_releases_outlined,
        color: isRequired ? colors.error : colors.primary,
      ),
      title: Text(
        isRequired
            ? (version.isEmpty ? '需要更新 UBAA' : '请更新到 UBAA $version')
            : (version.isEmpty ? '发现新版本' : '发现新版本 $version'),
      ),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (metaParts.isNotEmpty) ...[
            Text(
              metaParts.join(' · '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (isRequired) ...[
            Text(
              '当前版本暂时无法访问学校服务，请更新后再试。本机已保存的课表、日程和缓存内容仍可查看。',
              style: theme.textTheme.bodyMedium?.copyWith(color: colors.error),
            ),
            const SizedBox(height: 12),
          ] else if (state.isUrgentReminder) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '当前版本已落后较多，建议尽快更新以保持学校功能正常。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSecondaryContainer,
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          Text(
            (notes == null || notes.isEmpty) ? '暂无更新说明。' : notes,
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: () =>
                  unawaited(widget.controls.onOpenExternalUrl(_changelogUrl)),
              icon: const Icon(Icons.open_in_new, size: 16),
              label: const Text('查看完整更新日志'),
            ),
          ),
          if (state.downloadError case final error?) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: colors.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    error,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onErrorContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    children: [
                      if (state.canFallbackMirror)
                        TextButton(
                          onPressed: () => unawaited(
                            widget.controls.onStartDownload(useMirror: true),
                          ),
                          child: const Text('使用备用服务器下载'),
                        ),
                      TextButton(
                        onPressed: () => unawaited(
                          widget.controls.onOpenExternalUrl(fallbackUrl),
                        ),
                        child: const Text('浏览器手动下载'),
                      ),
                      if (_updateErrorDetailsAction(
                            context,
                            message: error,
                            issueId: state.issueId,
                          )
                          case final showDetails?)
                        TextButton(
                          onPressed: showDetails,
                          child: const Text('错误详情'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(isRequired ? '返回' : '稍后'),
        ),
        FilledButton(
          key: const ValueKey('update-dialog-primary'),
          onPressed: () => unawaited(widget.controls.onTriggerUpdate()),
          child: Text(
            state.supportsDirectUpdate
                ? (state.downloadError != null ? '重新下载' : '立即更新')
                : '前往商店更新',
          ),
        ),
      ],
    );
  }

  Widget _downloadingDialog(
    BuildContext context,
    AppUpdateUiSnapshot state,
    String version,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final verifying = state.stage == AppUpdateUiStage.verifying;
    final percent = state.progress == null
        ? null
        : (state.progress! * 100).round();
    final sourceLabel = switch (state.activeSource) {
      AppUpdateActiveSource.bhpan => '北航云盘',
      AppUpdateActiveSource.mirror => '官方备用服务器',
      null => '正在连接下载源',
    };
    final speed = uiFormatTransferSpeed(state.speedBytesPerSec);
    return AlertDialog(
      key: const ValueKey('update-downloading-dialog'),
      title: Text(verifying ? '正在校验安装包' : '正在下载 UBAA $version'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            sourceLabel,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(value: state.progress, minHeight: 6),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  verifying
                      ? '正在核对安装包完整性…'
                      : state.totalBytes > 0
                      ? '${formatByteSize(state.downloadedBytes)} / ${formatByteSize(state.totalBytes)}'
                      : '准备下载…',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              if (!verifying && speed.isNotEmpty)
                Text(
                  speed,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                )
              else if (percent != null)
                Text(
                  '$percent%',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: widget.controls.onCancelDownload,
          child: const Text('取消下载'),
        ),
        FilledButton.tonal(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('收起'),
        ),
      ],
    );
  }

  Widget _readyDialog(
    BuildContext context,
    AppUpdateUiSnapshot state,
    String version, {
    required bool isRequired,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final notes = state.update?.releaseNotes?.trim();
    final fallbackUrl = state.update?.url ?? _downloadPageUrl;
    return AlertDialog(
      key: const ValueKey('update-ready-dialog'),
      icon: Icon(Icons.check_circle_outline, color: colors.primary),
      title: Text(version.isEmpty ? '新版本已准备好' : 'UBAA $version 已准备好'),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            state.installNotice ?? '安装包已下载并校验通过，安装过程中应用可能会重启。',
            style: theme.textTheme.bodyMedium,
          ),
          if (notes != null && notes.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              notes,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: () =>
                  unawaited(widget.controls.onOpenExternalUrl(fallbackUrl)),
              icon: const Icon(Icons.open_in_new, size: 16),
              label: const Text('浏览器手动下载'),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(isRequired ? '返回' : '稍后安装'),
        ),
        FilledButton(
          key: const ValueKey('update-dialog-install'),
          onPressed: () => unawaited(widget.controls.onTriggerUpdate()),
          child: const Text('立即安装'),
        ),
      ],
    );
  }

  Widget _permissionDialog(BuildContext context) => AlertDialog(
    key: const ValueKey('update-permission-dialog'),
    icon: const Icon(Icons.security_outlined),
    title: const Text('需要安装应用权限'),
    content: const Text(
      '安装包已准备好。请在系统设置中允许 UBAA 安装应用，授权后返回 UBAA 将自动继续安装，无需重新下载。',
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('稍后'),
      ),
      FilledButton(
        onPressed: () => unawaited(widget.controls.onOpenPermissionSettings()),
        child: const Text('前往设置'),
      ),
    ],
  );

  Widget _installingDialog(BuildContext context) => const AlertDialog(
    key: ValueKey('update-installing-dialog'),
    title: Text('正在启动安装'),
    content: Row(
      children: [
        SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2.5),
        ),
        SizedBox(width: 16),
        Expanded(child: Text('请稍候，正在准备安装程序…')),
      ],
    ),
  );

  Widget _installFailedDialog(
    BuildContext context,
    AppUpdateUiSnapshot state, {
    required bool isRequired,
  }) {
    final fallbackUrl = state.update?.url ?? _downloadPageUrl;
    final errorMessage = state.installError ?? '安装未能完成，请重试或前往官网手动下载。';
    final showDetails = _updateErrorDetailsAction(
      context,
      message: errorMessage,
      issueId: state.issueId,
    );
    return AlertDialog(
      key: const ValueKey('update-install-failed-dialog'),
      icon: Icon(
        Icons.error_outline,
        color: Theme.of(context).colorScheme.error,
      ),
      title: const Text('未能完成更新'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(errorMessage),
          if (showDetails != null) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: showDetails,
              icon: const Icon(Icons.info_outline, size: 16),
              label: const Text('错误详情'),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () =>
              unawaited(widget.controls.onOpenExternalUrl(fallbackUrl)),
          child: const Text('手动下载'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(isRequired ? '返回' : '关闭'),
        ),
        FilledButton(
          onPressed: () => unawaited(widget.controls.onTriggerUpdate()),
          child: const Text('重试'),
        ),
      ],
    );
  }
}

VoidCallback? _updateErrorDetailsAction(
  BuildContext context, {
  required String message,
  required String? issueId,
}) => issueId == null
    ? null
    : uiErrorDetailsAction(
        context,
        UiError(
          code: UbaaErrorCode.upstreamUnavailable,
          kind: UbaaErrorKind.internal,
          title: '应用更新失败',
          message: message,
          issueId: issueId,
        ),
      );

/// 用户主动访问学校时被门控拒绝后的提示。返回 true 表示选择前往更新。
Future<bool> uiShowUpdateRequired(
  BuildContext context, {
  bool canUpdate = true,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('update-required-dialog'),
        icon: const Icon(Icons.system_update_outlined),
        title: const Text('需要更新'),
        content: const Text('当前版本暂时无法访问学校服务，请更新后再试。本机已保存的内容仍可查看。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('返回'),
          ),
          if (canUpdate)
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('前往更新'),
            ),
        ],
      ),
    ) ==
    true;

/// 新版本说明。返回 true 表示选择前往更新。
Future<bool> uiShowReleaseNotes(
  BuildContext context, {
  required String version,
  String? notes,
  bool canUpdate = true,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('新版本 $version'),
        scrollable: true,
        content: Text(
          (notes == null || notes.trim().isEmpty) ? '暂无更新说明。' : notes,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('稍后'),
          ),
          if (canUpdate)
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('前往更新'),
            ),
        ],
      ),
    ) ==
    true;

/// 弹窗级公告：只能通过确认按钮关闭。返回 true 表示用户已确认，调用方据此记为已读；
/// 弹窗被其他原因移除时返回 false，下次仍会显示。
Future<bool> uiShowAnnouncement(
  BuildContext context,
  AppAnnouncement announcement, {
  VoidCallback? onOpenLink,
}) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          key: ValueKey('announcement-dialog-${announcement.id}'),
          title: Text(announcement.title),
          scrollable: true,
          content: SelectableText(announcement.body),
          actions: [
            if (announcement.linkUrl != null && onOpenLink != null)
              TextButton(
                onPressed: onOpenLink,
                child: Text(announcement.linkText ?? '查看详情'),
              ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(announcement.confirmText ?? '知道了'),
            ),
          ],
        ),
      ),
    ) ==
    true;
