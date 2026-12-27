import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/theme.dart';
import '../common/app_links.dart' show uiShowAppLinkFailure;
import '../shared/layout/rail_identity.dart' show UiAppIcon;
import '../shared/loading.dart' show LoadingGlyph;
import 'app_service/notices.dart' show uiShowUpdateDialog;
import 'app_service/privacy.dart' show uiShowPrivacyPolicy;
import 'app_service/update_controls.dart';

final _changelogUrl = Uri.parse('https://www.ubaa.top/changelog/');
final _downloadPageUrl = Uri.parse('https://www.ubaa.top/download');

class AboutView extends StatefulWidget {
  const AboutView({
    super.key,
    this.loadVersion,
    this.openLink,
    this.updateControls,
  });

  final Future<String?> Function()? loadVersion;
  final Future<bool> Function(AppLink)? openLink;
  final AppUpdateControls? updateControls;

  @override
  State<AboutView> createState() => _AboutViewState();
}

class _AboutViewState extends State<AboutView> {
  String? version;
  bool loading = true, opening = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadVersion());
  }

  Future<void> _loadVersion() async {
    setState(() => loading = true);
    String? value;
    try {
      value = await widget.loadVersion?.call();
    } on Object {
      value = null;
    }
    if (!mounted) return;
    setState(() {
      loading = false;
      version = value;
    });
  }

  Future<void> _open(AppLink link) async {
    if (opening) return;
    setState(() => opening = true);
    var opened = false;
    try {
      opened = await widget.openLink?.call(link) ?? false;
    } on Object {
      opened = false;
    }
    if (!mounted) return;
    setState(() => opening = false);
    if (opened || !TickerMode.valuesOf(context).enabled) return;
    await uiShowAppLinkFailure(context, link);
  }

  Future<void> _handleCheckUpdate(AppUpdateControls controls) async {
    final snapshot = controls.state;
    if (snapshot.isDownloading ||
        snapshot.isReadyToInstall ||
        snapshot.stage == AppUpdateUiStage.awaitingPermission ||
        snapshot.stage == AppUpdateUiStage.installing ||
        snapshot.stage == AppUpdateUiStage.installFailed) {
      await uiShowUpdateDialog(context, controls: controls);
      return;
    }
    if (snapshot.stage == AppUpdateUiStage.checking) return;
    await controls.onCheckNow();
    if (!mounted || !TickerMode.valuesOf(context).enabled) return;
    final after = controls.state;
    if (!after.isAvailable && !after.isReadyToInstall) return;
    if (controls.isHarmonyStore && controls.onShowStoreUpdateDialog != null) {
      final shown = await controls.onShowStoreUpdateDialog!();
      if (shown || !mounted || !TickerMode.valuesOf(context).enabled) return;
    }
    await uiShowUpdateDialog(context, controls: controls);
  }

  Widget _buildUpdateTile(BuildContext context, AppUpdateControls? controls) {
    if (controls == null) {
      return const ListTile(
        key: ValueKey('about-check-update'),
        leading: Icon(Icons.system_update_outlined),
        title: Text('检查更新'),
        subtitle: Text('当前版本未启用在线更新'),
        enabled: false,
      );
    }
    return ListenableBuilder(
      listenable: controls.listenable,
      builder: (context, _) {
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        final state = controls.state;
        final versionLabel =
            state.update?.latestVersion ?? state.asset?.version;
        final percent = state.progress == null
            ? null
            : (state.progress! * 100).round();
        final (
          String? badgeText,
          Color? badgeBg,
          Color? badgeFg,
          bool busy,
        ) = switch (state.stage) {
          AppUpdateUiStage.checking => ('正在检查…', null, null, true),
          AppUpdateUiStage.upToDate => (
            '已是最新版本',
            null,
            colors.onSurfaceVariant,
            false,
          ),
          AppUpdateUiStage.checkFailed => (
            '检查失败，点击重试',
            null,
            colors.error,
            false,
          ),
          AppUpdateUiStage.readyToInstall => (
            '立即安装',
            colors.primaryContainer,
            colors.onPrimaryContainer,
            false,
          ),
          AppUpdateUiStage.downloading => (
            percent == null ? '正在下载…' : '下载中 $percent%',
            colors.secondaryContainer,
            colors.onSecondaryContainer,
            false,
          ),
          AppUpdateUiStage.verifying => (
            '正在校验…',
            colors.secondaryContainer,
            colors.onSecondaryContainer,
            false,
          ),
          AppUpdateUiStage.awaitingPermission => (
            '等待授权',
            colors.tertiaryContainer,
            colors.onTertiaryContainer,
            false,
          ),
          AppUpdateUiStage.installing => ('正在安装…', null, null, true),
          AppUpdateUiStage.installFailed => (
            '安装失败，点击查看',
            null,
            colors.error,
            false,
          ),
          AppUpdateUiStage.available => (
            versionLabel == null ? '发现新版本' : '新版本 $versionLabel',
            colors.primaryContainer,
            colors.onPrimaryContainer,
            false,
          ),
          AppUpdateUiStage.idle => (null, null, null, false),
        };
        Widget trailing;
        if (busy) {
          trailing = const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          );
        } else if (badgeText != null && badgeBg != null) {
          trailing = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: Text(
                    badgeText,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: badgeFg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              const Icon(Icons.chevron_right, size: 18),
            ],
          );
        } else if (badgeText != null) {
          trailing = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                badgeText,
                style: theme.textTheme.bodySmall?.copyWith(color: badgeFg),
              ),
              const SizedBox(width: 4),
              const Icon(Icons.chevron_right, size: 18),
            ],
          );
        } else {
          trailing = const Icon(Icons.chevron_right, size: 18);
        }
        return ListTile(
          key: const ValueKey('about-check-update'),
          leading: const Icon(Icons.system_update_outlined),
          title: const Text('检查更新'),
          trailing: trailing,
          onTap: busy ? null : () => unawaited(_handleCheckUpdate(controls)),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final updateControls = widget.updateControls;
    return ListView(
      padding: UbaaTheme.pageInsets(context, top: 8),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Row(
              children: [
                const UiAppIcon(size: 64),
                const SizedBox(width: 20),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'UBAA',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '校园生活助手',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (loading && version == null)
                        const LoadingGlyph()
                      else
                        Text(
                          version == null ? '版本信息暂不可用' : '版本 $version',
                          style: theme.textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
                if (!loading && version == null && widget.loadVersion != null)
                  TextButton(
                    onPressed: _loadVersion,
                    child: const Text('重新读取版本'),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Column(
            children: [
              _buildUpdateTile(context, updateControls),
              if (updateControls != null) ...[
                const Divider(height: 1, indent: 16),
                ListTile(
                  key: const ValueKey('about-changelog'),
                  leading: const Icon(Icons.article_outlined),
                  title: const Text('更新日志'),
                  trailing: const Icon(Icons.open_in_new, size: 18),
                  onTap: () => unawaited(
                    updateControls.onOpenExternalUrl(_changelogUrl),
                  ),
                ),
                const Divider(height: 1, indent: 16),
                ListTile(
                  key: const ValueKey('about-download-page'),
                  leading: const Icon(Icons.download_outlined),
                  title: const Text('官方下载页面'),
                  trailing: const Icon(Icons.open_in_new, size: 18),
                  onTap: () => unawaited(
                    updateControls.onOpenExternalUrl(_downloadPageUrl),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Column(
            children: [
              for (final (i, link) in AppLink.aboutLinks.indexed) ...[
                if (i > 0) const Divider(height: 1, indent: 16),
                ListTile(
                  enabled: !opening,
                  leading: Icon(
                    link == AppLink.project
                        ? Icons.code
                        : Icons.feedback_outlined,
                  ),
                  title: Text(link.label),
                  trailing: const Icon(Icons.open_in_new, size: 18),
                  onTap: () => _open(link),
                ),
              ],
              const Divider(height: 1, indent: 16),
              ListTile(
                leading: const Icon(Icons.privacy_tip_outlined),
                title: const Text('隐私政策'),
                trailing: const Icon(Icons.chevron_right, size: 18),
                onTap: () => uiShowPrivacyPolicy(context, bundledPrivacyPolicy),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            '本软件由学生开发者制作并维护，为第三方工具，与北京航空航天大学官方无任何利益关系',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}
