import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/services/cloud_sync.dart';

import '../../common/section.dart';
import '../../shared/feedback.dart';
import '../../shared/layout/sub_page_scaffold.dart';
import '../../shared/loading.dart' show LoadingGlyph;
import '../../theme.dart';
import 'dialogs.dart';
import 'format.dart';

/// 统一云端同步中心页。
class CloudSyncPage extends StatefulWidget {
  const CloudSyncPage({
    super.key,
    required this.service,
    this.bhpanService,
    this.onOpenBhpanFolder,
  });

  final CloudSyncService service;
  final BhpanService? bhpanService;
  final VoidCallback? onOpenBhpanFolder;

  @override
  State<CloudSyncPage> createState() => _CloudSyncPageState();
}

class _CloudSyncPageState extends State<CloudSyncPage> {
  BhpanQuota? _quota;
  bool _preferencesExpanded = false;
  bool _actionBusy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadQuota());
  }

  Future<void> _loadQuota() async {
    final bhpan = widget.bhpanService;
    if (bhpan == null) return;
    try {
      final quota = await bhpan.quota();
      if (mounted) setState(() => _quota = quota);
    } on Object {
      // 配额为增强信息，读取失败不阻塞同步中心主功能。
    }
  }

  Future<void> _run(Future<void> Function() action, {String? done}) async {
    if (_actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      await action();
      if (mounted && done != null) {
        UbaaFeedback.show(context, done, kind: UbaaFeedbackKind.success);
      }
    } on Object catch (error) {
      if (mounted) {
        UbaaFeedback.show(
          context,
          cloudSyncErrorMessage(error),
          kind: UbaaFeedbackKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _enableFull({bool onlySetPassphrase = false}) async {
    final result = await showCloudSyncEnableDialog(
      context,
      service: widget.service,
      onlySetPassphrase: onlySetPassphrase,
    );
    if (!mounted || result == null) return;
    UbaaFeedback.show(
      context,
      result == CloudSyncEnableResult.full ? '已开启全量云端同步' : '已开启日程与基础偏好同步',
      kind: UbaaFeedbackKind.success,
    );
  }

  Future<void> _enableBasicOnly() => _run(
    () => widget.service.enableBasicCloudSyncOnly(),
    done: '已开启日程与基础偏好同步',
  );

  Future<void> _unlock() async {
    final lastError = widget.service.value.lastError;
    final vaultIds = lastError is CloudSyncError
        ? lastError.vaultIds
        : const <String>[];
    final ok = await showCloudSyncUnlockDialog(
      context,
      service: widget.service,
      initialVaultIds: vaultIds,
    );
    if (mounted && ok) {
      UbaaFeedback.show(context, '已解锁同步口令', kind: UbaaFeedbackKind.success);
      await _run(() => widget.service.pullAll(background: false));
    }
  }

  Future<void> _changePassphrase() async {
    final ok = await showCloudSyncChangePassphraseDialog(
      context,
      service: widget.service,
    );
    if (mounted && ok) {
      UbaaFeedback.show(context, '已更新同步口令', kind: UbaaFeedbackKind.success);
    }
  }

  Future<void> _resetVault() async {
    final ok = await showCloudSyncResetVaultDialog(
      context,
      service: widget.service,
    );
    if (mounted && ok) {
      UbaaFeedback.show(context, '已重置加密同步库', kind: UbaaFeedbackKind.success);
    }
  }

  Future<void> _disableSync() async {
    if (!await showCloudSyncDisableDialog(context) || !mounted) return;
    await _run(
      () => widget.service.disableCloudSync(),
      done: '已在本地停用云端同步，本机与云端数据已保留',
    );
  }

  Future<void> _republishUnknownDomains(CloudSyncSnapshot snapshot) async {
    final targets = snapshot.domains.values
        .where(
          (d) =>
              d.enabled &&
              (d.status == SyncStatus.outcomeUnknown ||
                  d.status == SyncStatus.conflict ||
                  d.status == SyncStatus.failed),
        )
        .map((d) => d.domain)
        .toList();
    if (targets.isEmpty) {
      await _run(
        () => widget.service.syncAll(forcePush: true),
        done: '已重新发布同步数据',
      );
      return;
    }
    await _run(() async {
      for (final domain in targets) {
        await widget.service.pushDomain(domain, forceRepublish: true);
      }
    }, done: '已放弃旧核对并重新发布');
  }

  void _openMenu(String value, CloudSyncSnapshot snapshot) {
    switch (value) {
      case 'pull':
        unawaited(_run(() => widget.service.pullAll(background: false)));
      case 'republish':
        unawaited(_republishUnknownDomains(snapshot));
      case 'disable':
        unawaited(_disableSync());
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 600;
    return ValueListenableBuilder<CloudSyncSnapshot>(
      valueListenable: widget.service,
      builder: (context, snapshot, _) {
        final health = summarizeCloudSync(snapshot);
        final canRepublish =
            snapshot.masterEnabled &&
            (health.hasOutcomeUnknown ||
                health.hasConflict ||
                health.hasFailed);
        return UiSubPageScaffold(
          appBar: AppBar(
            toolbarHeight: UbaaTheme.appBarHeight(wide),
            titleSpacing: 4,
            title: const Text('云端同步'),
            actions: [
              PopupMenuButton<String>(
                key: const ValueKey('cloud-sync-more-menu'),
                tooltip: '更多操作',
                onSelected: (value) => _openMenu(value, snapshot),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    key: const ValueKey('cloud-sync-menu-pull'),
                    value: 'pull',
                    enabled: snapshot.masterEnabled && !snapshot.busy,
                    child: const Row(
                      children: [
                        Icon(Icons.download_outlined, size: 20),
                        SizedBox(width: 12),
                        Text('仅拉取核对'),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    key: const ValueKey('cloud-sync-menu-republish'),
                    value: 'republish',
                    enabled: canRepublish && !snapshot.busy,
                    child: const Row(
                      children: [
                        Icon(Icons.restart_alt_outlined, size: 20),
                        SizedBox(width: 12),
                        Text('放弃未知状态并重新同步'),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    key: const ValueKey('cloud-sync-menu-disable'),
                    value: 'disable',
                    enabled: snapshot.masterEnabled && !snapshot.busy,
                    child: const Row(
                      children: [
                        Icon(Icons.cloud_off_outlined, size: 20),
                        SizedBox(width: 12),
                        Text('停用云端同步'),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          maxWidth: UbaaTheme.narrowPageMaxWidth,
          body: ListView(
            padding: UbaaTheme.pageInsets(context, top: 8, bottom: 28),
            children: [
              _buildStatusCard(context, snapshot, health),
              if (!snapshot.masterEnabled) ...[
                const SizedBox(height: 16),
                _buildOnboardingCard(context, snapshot),
              ],
              const SizedBox(height: 16),
              const UiSectionTitle('同步内容'),
              _buildDomainsCard(context, snapshot),
              const SizedBox(height: 16),
              const UiSectionTitle('同步口令与云盘'),
              _buildVaultAndDriveCard(context, snapshot),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStatusCard(
    BuildContext context,
    CloudSyncSnapshot snapshot,
    CloudSyncHealth health,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tone = cloudSyncToneColor(health.tone, colors);
    final lastTime = cloudSyncFormatTime(snapshot.lastSuccessfulSyncAt);
    final quota = _quota;
    final canSync = snapshot.masterEnabled && !snapshot.busy && !_actionBusy;

    return Card(
      key: const ValueKey('cloud-sync-status-card'),
      color: Color.alphaBlend(
        tone.withValues(alpha: .07),
        colors.surfaceContainerLow,
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: tone.withValues(alpha: .15),
                    shape: BoxShape.circle,
                  ),
                  child: snapshot.busy
                      ? Padding(
                          padding: const EdgeInsets.all(11),
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: tone,
                          ),
                        )
                      : Icon(health.icon, color: tone, size: 22),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        health.title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '上次同步：$lastTime · 北航云盘直连',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      if (quota != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          '云盘空间：${formatByteSize(quota.usedBytes)} / ${formatByteSize(quota.allocatedBytes)}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (snapshot.masterEnabled &&
                (health.hasFailed ||
                    health.hasOutcomeUnknown ||
                    health.needsVaultUnlock ||
                    (health.hasUnverified &&
                        snapshot.lastSuccessfulSyncAt == null))) ...[
              const SizedBox(height: 12),
              Text(
                health.subtitle,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tone,
                  height: 1.4,
                ),
              ),
            ],
            if (health.strayCount > 0) ...[
              const SizedBox(height: 12),
              CloudSyncWeakBanner(
                icon: Icons.folder_outlined,
                warning: true,
                message: '同步目录中发现 ${health.strayCount} 个无关文件，不会影响正常同步。',
                actionLabel: widget.onOpenBhpanFolder != null ? '在云盘中查看' : null,
                onTap: () => widget.onOpenBhpanFolder?.call(),
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!snapshot.masterEnabled)
                  FilledButton.icon(
                    key: const ValueKey('cloud-sync-enable-btn'),
                    onPressed: _actionBusy ? null : () => _enableFull(),
                    icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                    label: const Text('开启云端同步'),
                  )
                else if (health.hasOutcomeUnknown || health.hasConflict) ...[
                  FilledButton.icon(
                    key: const ValueKey('cloud-sync-verify-btn'),
                    onPressed: canSync
                        ? () => _run(
                            () => widget.service.pullAll(background: false),
                          )
                        : null,
                    icon: const Icon(Icons.search_outlined, size: 18),
                    label: const Text('只读核对'),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('cloud-sync-republish-btn'),
                    onPressed: canSync
                        ? () => _republishUnknownDomains(snapshot)
                        : null,
                    icon: const Icon(Icons.restart_alt_outlined, size: 18),
                    label: const Text('放弃旧核对并重新发布'),
                  ),
                ] else if (health.needsVaultUnlock) ...[
                  FilledButton.icon(
                    key: const ValueKey('cloud-sync-unlock-btn'),
                    onPressed: _actionBusy ? null : _unlock,
                    icon: const Icon(Icons.lock_open_outlined, size: 18),
                    label: const Text('输入口令解锁'),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('cloud-sync-sync-now'),
                    onPressed: canSync
                        ? () => _run(() => widget.service.syncAll())
                        : null,
                    icon: snapshot.busy
                        ? const LoadingGlyph(dimension: 16)
                        : const Icon(Icons.sync, size: 18),
                    label: const Text('立即同步'),
                  ),
                ] else
                  FilledButton.icon(
                    key: const ValueKey('cloud-sync-sync-now'),
                    onPressed: canSync
                        ? () => _run(() => widget.service.syncAll())
                        : null,
                    icon: snapshot.busy
                        ? LoadingGlyph(dimension: 16, color: colors.onPrimary)
                        : const Icon(Icons.sync, size: 18),
                    label: const Text('立即同步'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOnboardingCard(
    BuildContext context,
    CloudSyncSnapshot snapshot,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '一步开启全部同步',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '默认同步日程、偏好、AI 记忆与对话历史、模型配置与 API 密钥、邮箱设置与专用密码、研讨室常用信息与已导入课表。敏感数据经单一口令端到端加密后存放于个人北航云盘 UBAA/ 目录。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const ValueKey('cloud-sync-basic-entry'),
                onPressed: _actionBusy ? null : _enableBasicOnly,
                child: const Text('暂不设口令，仅同步日程与基础偏好'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDomainsCard(BuildContext context, CloudSyncSnapshot snapshot) {
    final hasVault = snapshot.vaultIdentity != null || snapshot.vaultUnlocked;
    final unlocked = snapshot.vaultUnlocked;

    Widget domainSwitch({
      required SyncDomain domain,
      required String title,
      required IconData icon,
      String? extraNote,
      Widget? trailingAction,
      Key? tileKey,
    }) {
      final summary = snapshot.domains[domain];
      final requiresVault = domain.requiresVault;
      final blockedByVault = requiresVault && (!hasVault || !unlocked);
      final enabled =
          summary?.enabled ?? (snapshot.masterEnabled && !requiresVault);
      final subtitle = cloudSyncDomainStatusText(
        summary,
        vaultUnlocked: unlocked,
        hasVault: hasVault,
        requiresVault: requiresVault,
        extraNote: extraNote,
      );
      return SwitchListTile(
        key: tileKey,
        secondary: Icon(icon),
        title: Text(title),
        subtitle: Row(
          children: [
            Expanded(child: Text(subtitle)),
            if (trailingAction != null) trailingAction,
          ],
        ),
        value: enabled && !blockedByVault,
        onChanged: !snapshot.masterEnabled || _actionBusy
            ? null
            : (next) {
                if (blockedByVault) {
                  if (!hasVault) {
                    unawaited(_enableFull(onlySetPassphrase: true));
                  } else {
                    unawaited(_unlock());
                  }
                  return;
                }
                unawaited(
                  _run(() => widget.service.setDomainEnabled(domain, next)),
                );
              },
      );
    }

    return Card(
      child: Column(
        children: [
          domainSwitch(
            tileKey: const ValueKey('cloud-sync-domain-agenda'),
            domain: SyncDomain.agenda,
            title: '日程与待办',
            icon: Icons.event_note_outlined,
          ),
          const Divider(height: 1, indent: 16),
          domainSwitch(
            tileKey: const ValueKey('cloud-sync-domain-preferences'),
            domain: SyncDomain.preferences,
            title: '偏好与快捷设置',
            icon: Icons.tune_outlined,
            trailingAction: IconButton(
              key: const ValueKey('cloud-sync-expand-preferences'),
              tooltip: _preferencesExpanded ? '收起子项' : '展开子项',
              visualDensity: VisualDensity.compact,
              onPressed: () =>
                  setState(() => _preferencesExpanded = !_preferencesExpanded),
              icon: Icon(
                _preferencesExpanded ? Icons.expand_less : Icons.expand_more,
                size: 20,
              ),
            ),
          ),
          if (_preferencesExpanded)
            Padding(
              padding: const EdgeInsets.only(left: 28),
              child: SwitchListTile(
                key: const ValueKey('cloud-sync-theme-mode-switch'),
                title: const Text('同步外观深浅色模式'),
                subtitle: const Text('默认关闭，方便电脑深色与手机浅色分别设置'),
                value: snapshot.syncThemeMode,
                onChanged: !snapshot.masterEnabled || _actionBusy
                    ? null
                    : (next) => unawaited(
                        _run(() => widget.service.setSyncThemeMode(next)),
                      ),
              ),
            ),
          const Divider(height: 1, indent: 16),
          domainSwitch(
            tileKey: const ValueKey('cloud-sync-domain-aiMemory'),
            domain: SyncDomain.aiMemory,
            title: 'AI 个人记忆',
            icon: Icons.psychology_outlined,
          ),
          const Divider(height: 1, indent: 16),
          domainSwitch(
            tileKey: const ValueKey('cloud-sync-domain-aiHistory'),
            domain: SyncDomain.aiHistory,
            title: 'AI 对话历史',
            icon: Icons.history_outlined,
            extraNote: '按需拉取，省流量',
          ),
          const Divider(height: 1, indent: 16),
          domainSwitch(
            tileKey: const ValueKey('cloud-sync-domain-secretsVault'),
            domain: SyncDomain.secretsVault,
            title: 'AI 模型密钥与邮箱专用密码',
            icon: Icons.key_outlined,
            extraNote: '端到端加密',
          ),
          const Divider(height: 1, indent: 16),
          domainSwitch(
            tileKey: const ValueKey('cloud-sync-domain-privatePreferences'),
            domain: SyncDomain.privatePreferences,
            title: '模型配置、邮箱别名与研讨室常用信息',
            icon: Icons.manage_accounts_outlined,
            extraNote: '端到端加密',
          ),
          const Divider(height: 1, indent: 16),
          domainSwitch(
            tileKey: const ValueKey('cloud-sync-domain-importedSchedules'),
            domain: SyncDomain.importedSchedules,
            title: '已导入整学期课表',
            icon: Icons.calendar_month_outlined,
            extraNote: '端到端加密',
          ),
        ],
      ),
    );
  }

  Widget _buildVaultAndDriveCard(
    BuildContext context,
    CloudSyncSnapshot snapshot,
  ) {
    final hasVault = snapshot.vaultIdentity != null || snapshot.vaultUnlocked;
    final statusText = !hasVault
        ? '未设置'
        : snapshot.vaultUnlocked
        ? '已解锁 · 本机免输'
        : '待输入解锁';

    return Card(
      child: Column(
        children: [
          ListTile(
            key: const ValueKey('cloud-sync-passphrase-row'),
            leading: const Icon(Icons.lock_outline),
            title: const Text('同步口令'),
            subtitle: Text(statusText),
            trailing: !hasVault
                ? TextButton(
                    key: const ValueKey('cloud-sync-set-passphrase-btn'),
                    onPressed: _actionBusy
                        ? null
                        : () => _enableFull(onlySetPassphrase: true),
                    child: const Text('设置'),
                  )
                : !snapshot.vaultUnlocked
                ? TextButton(
                    onPressed: _actionBusy ? null : _unlock,
                    child: const Text('解锁'),
                  )
                : null,
          ),
          if (hasVault && snapshot.vaultUnlocked) ...[
            const Divider(height: 1, indent: 16),
            ListTile(
              key: const ValueKey('cloud-sync-change-passphrase-btn'),
              leading: const Icon(Icons.password_outlined),
              title: const Text('修改口令'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _actionBusy ? null : _changePassphrase,
            ),
            const Divider(height: 1, indent: 16),
            ListTile(
              key: const ValueKey('cloud-sync-lock-vault-btn'),
              leading: const Icon(Icons.phonelink_lock_outlined),
              title: const Text('锁定本机'),
              subtitle: const Text('清除本机缓存的解锁密钥，下次需重新输入口令'),
              onTap: _actionBusy
                  ? null
                  : () => _run(
                      () => widget.service.lockLocalVault(),
                      done: '已锁定本机同步密钥',
                    ),
            ),
          ],
          if (hasVault) ...[
            const Divider(height: 1, indent: 16),
            ListTile(
              key: const ValueKey('cloud-sync-reset-vault-btn'),
              leading: const Icon(Icons.refresh_outlined),
              title: const Text('忘记口令 · 重置加密同步'),
              subtitle: const Text('使用本机明文重新建立加密库，不影响日程与基础偏好'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _actionBusy ? null : _resetVault,
            ),
          ],
          const Divider(height: 1, indent: 16),
          ListTile(
            key: const ValueKey('cloud-sync-open-bhpan'),
            leading: const Icon(Icons.folder_outlined),
            title: const Text('在云盘中查看'),
            subtitle: const Text('打开个人北航云盘 UBAA 目录'),
            trailing: const Icon(Icons.chevron_right),
            onTap: widget.onOpenBhpanFolder,
          ),
        ],
      ),
    );
  }
}
