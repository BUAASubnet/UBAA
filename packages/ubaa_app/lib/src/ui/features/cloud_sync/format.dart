import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/services/cloud_sync.dart';

import '../../shared/sync_status.dart' show uiFormatSyncTime;
import '../../theme.dart' show UbaaTheme;

/// 强制 WebVPN 无法直连云盘时的统一准确提示文案（校内校外默认直连）。
const cloudSyncWebVpnNotice =
    '当前处于强制 WebVPN 模式，暂无法直连云盘；北航云盘校内校外均可直连，切换为自动连接即可继续同步';

/// 格式化同步时间：1 分钟内显示「刚刚」，其余复用 [uiFormatSyncTime]。
String cloudSyncFormatTime(int? epochMs, {DateTime? now}) {
  if (epochMs == null || epochMs <= 0) return '尚未同步';
  final time = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final ref = now ?? clock.now();
  final diff = ref.difference(time);
  if (!diff.isNegative && diff.inSeconds < 60) return '刚刚';
  return uiFormatSyncTime(time, now: ref);
}

enum CloudSyncTone { neutral, primary, success, warning }

Color cloudSyncToneColor(CloudSyncTone tone, ColorScheme colors) =>
    switch (tone) {
      CloudSyncTone.neutral => colors.onSurfaceVariant,
      CloudSyncTone.primary => colors.primary,
      CloudSyncTone.success => UbaaTheme.success(colors),
      CloudSyncTone.warning => UbaaTheme.warning(colors),
    };

String cloudSyncPhaseLabel(SyncPhase phase) => switch (phase) {
  SyncPhase.idle => '正在同步…',
  SyncPhase.connecting => '正在连接北航云盘…',
  SyncPhase.locating => '正在检查云端目录…',
  SyncPhase.creatingDirectory => '正在创建云端目录…',
  SyncPhase.downloading => '正在读取云端变更…',
  SyncPhase.uploading => '正在上传本机修改…',
  SyncPhase.verifying => '正在核对同步结果…',
};

/// 汇总快照上的异常指标，供设置入口、日程弱提示条和同步中心共用。
final class CloudSyncHealth {
  const CloudSyncHealth({
    required this.title,
    required this.subtitle,
    required this.tone,
    required this.icon,
    required this.pendingCount,
    required this.strayCount,
    required this.hasOutcomeUnknown,
    required this.hasConflict,
    required this.hasUnverified,
    required this.hasFailed,
    required this.needsVaultUnlock,
    required this.hasEncryptedEnabled,
  });

  final String title;
  final String subtitle;
  final CloudSyncTone tone;
  final IconData icon;
  final int pendingCount;
  final int strayCount;
  final bool hasOutcomeUnknown;
  final bool hasConflict;
  final bool hasUnverified;
  final bool hasFailed;
  final bool needsVaultUnlock;
  final bool hasEncryptedEnabled;

  bool get needsAttention =>
      hasOutcomeUnknown ||
      hasConflict ||
      hasUnverified ||
      hasFailed ||
      needsVaultUnlock ||
      strayCount > 0;
}

CloudSyncHealth summarizeCloudSync(
  CloudSyncSnapshot snapshot, {
  DateTime? now,
}) {
  final domains = snapshot.domains.values;
  final pendingCount = domains.fold<int>(
    0,
    (sum, item) => item.enabled ? sum + item.pendingCount : sum,
  );
  final strayCount = domains.fold<int>(0, (sum, item) => sum + item.strayCount);
  final hasOutcomeUnknown = domains.any(
    (d) => d.enabled && d.status == SyncStatus.outcomeUnknown,
  );
  final hasConflict = domains.any(
    (d) => d.enabled && d.status == SyncStatus.conflict,
  );
  final hasUnverified = domains.any(
    (d) => d.enabled && d.status == SyncStatus.unverified,
  );
  final hasFailed =
      snapshot.lastError != null ||
      domains.any((d) => d.enabled && d.status == SyncStatus.failed);
  final hasEncryptedEnabled = domains.any(
    (d) => d.enabled && d.domain.requiresVault,
  );
  final needsVaultUnlock =
      snapshot.masterEnabled &&
      !snapshot.vaultUnlocked &&
      (snapshot.vaultIdentity != null || hasEncryptedEnabled);

  if (!snapshot.masterEnabled) {
    final hasPresence = snapshot.detectedCloudPresence?.hasAnyData == true;
    return CloudSyncHealth(
      title: '未开启云端同步',
      subtitle: hasPresence ? '检测到云盘已有同步数据，点此恢复' : '通过个人北航云盘自动同步日程、偏好、AI 与邮箱设置',
      tone: hasPresence ? CloudSyncTone.warning : CloudSyncTone.neutral,
      icon: hasPresence ? Icons.cloud_download_outlined : Icons.cloud_outlined,
      pendingCount: pendingCount,
      strayCount: strayCount,
      hasOutcomeUnknown: false,
      hasConflict: false,
      hasUnverified: false,
      hasFailed: false,
      needsVaultUnlock: false,
      hasEncryptedEnabled: false,
    );
  }

  if (snapshot.busy) {
    return CloudSyncHealth(
      title: '正在同步…',
      subtitle: cloudSyncPhaseLabel(snapshot.activePhase),
      tone: CloudSyncTone.primary,
      icon: Icons.sync,
      pendingCount: pendingCount,
      strayCount: strayCount,
      hasOutcomeUnknown: hasOutcomeUnknown,
      hasConflict: hasConflict,
      hasUnverified: hasUnverified,
      hasFailed: hasFailed,
      needsVaultUnlock: needsVaultUnlock,
      hasEncryptedEnabled: hasEncryptedEnabled,
    );
  }

  if (hasOutcomeUnknown) {
    return CloudSyncHealth(
      title: '上次同步结果待核对',
      subtitle: '请先只读核对，确认结果后再继续写入',
      tone: CloudSyncTone.warning,
      icon: Icons.cloud_sync_outlined,
      pendingCount: pendingCount,
      strayCount: strayCount,
      hasOutcomeUnknown: true,
      hasConflict: hasConflict,
      hasUnverified: hasUnverified,
      hasFailed: hasFailed,
      needsVaultUnlock: needsVaultUnlock,
      hasEncryptedEnabled: hasEncryptedEnabled,
    );
  }

  if (needsVaultUnlock) {
    return CloudSyncHealth(
      title: '有加密数据待解锁',
      subtitle: '输入同步口令以恢复 AI、邮箱与加密数据同步',
      tone: CloudSyncTone.warning,
      icon: Icons.lock_outline,
      pendingCount: pendingCount,
      strayCount: strayCount,
      hasOutcomeUnknown: false,
      hasConflict: hasConflict,
      hasUnverified: hasUnverified,
      hasFailed: hasFailed,
      needsVaultUnlock: true,
      hasEncryptedEnabled: hasEncryptedEnabled,
    );
  }

  if (hasUnverified) {
    return CloudSyncHealth(
      title: '同步未能完成',
      subtitle: cloudSyncWebVpnNotice,
      tone: CloudSyncTone.warning,
      icon: Icons.wifi_tethering_error_outlined,
      pendingCount: pendingCount,
      strayCount: strayCount,
      hasOutcomeUnknown: false,
      hasConflict: hasConflict,
      hasUnverified: true,
      hasFailed: hasFailed,
      needsVaultUnlock: false,
      hasEncryptedEnabled: hasEncryptedEnabled,
    );
  }

  if (hasFailed) {
    return CloudSyncHealth(
      title: '同步未能完成',
      subtitle: cloudSyncErrorMessage(snapshot.lastError),
      tone: CloudSyncTone.warning,
      icon: Icons.cloud_off_outlined,
      pendingCount: pendingCount,
      strayCount: strayCount,
      hasOutcomeUnknown: false,
      hasConflict: hasConflict,
      hasUnverified: false,
      hasFailed: true,
      needsVaultUnlock: false,
      hasEncryptedEnabled: hasEncryptedEnabled,
    );
  }

  if (hasConflict) {
    return CloudSyncHealth(
      title: '云端数据已更新',
      subtitle: '存在需要核对的远端冲突，请点击同步中心处理',
      tone: CloudSyncTone.warning,
      icon: Icons.merge_type_outlined,
      pendingCount: pendingCount,
      strayCount: strayCount,
      hasOutcomeUnknown: false,
      hasConflict: true,
      hasUnverified: false,
      hasFailed: false,
      needsVaultUnlock: false,
      hasEncryptedEnabled: hasEncryptedEnabled,
    );
  }

  if (pendingCount > 0) {
    return CloudSyncHealth(
      title: '有 $pendingCount 条修改待同步',
      subtitle: '本机修改已保存，稍后将自动同步到云盘',
      tone: CloudSyncTone.warning,
      icon: Icons.cloud_upload_outlined,
      pendingCount: pendingCount,
      strayCount: strayCount,
      hasOutcomeUnknown: false,
      hasConflict: false,
      hasUnverified: false,
      hasFailed: false,
      needsVaultUnlock: false,
      hasEncryptedEnabled: hasEncryptedEnabled,
    );
  }

  final lastTime = cloudSyncFormatTime(snapshot.lastSuccessfulSyncAt, now: now);
  return CloudSyncHealth(
    title: '已同步',
    subtitle: snapshot.lastSuccessfulSyncAt == null
        ? '个人北航云盘（直连）· 日程、偏好、AI 等'
        : '已同步 · $lastTime · 日程、偏好、AI 等',
    tone: CloudSyncTone.success,
    icon: Icons.cloud_done_rounded,
    pendingCount: 0,
    strayCount: strayCount,
    hasOutcomeUnknown: false,
    hasConflict: false,
    hasUnverified: false,
    hasFailed: false,
    needsVaultUnlock: false,
    hasEncryptedEnabled: hasEncryptedEnabled,
  );
}

String cloudSyncErrorMessage(Object? error) => switch (error) {
  CloudSyncError(:final message) when message.isNotEmpty => message,
  UiError(:final message) when message.isNotEmpty => message,
  _ => '同步未能完成，本机数据已保留，可稍后重试',
};

String cloudSyncDomainLabel(SyncDomain domain) => switch (domain) {
  SyncDomain.agenda => '日程与待办',
  SyncDomain.preferences => '偏好与快捷设置',
  SyncDomain.aiMemory => 'AI 个人记忆',
  SyncDomain.aiHistory => 'AI 对话历史',
  SyncDomain.secretsVault => 'AI 模型配置与邮箱密码',
  SyncDomain.privatePreferences => '研讨室常用信息',
  SyncDomain.importedSchedules => '已导入整学期课表',
};

String cloudSyncDomainStatusText(
  SyncDomainSummary? summary, {
  required bool vaultUnlocked,
  required bool hasVault,
  required bool requiresVault,
  String? extraNote,
  DateTime? now,
}) {
  final parts = <String>[];
  if (extraNote != null && extraNote.isNotEmpty) {
    parts.add(extraNote);
  }
  if (summary == null) {
    if (requiresVault && !hasVault) {
      parts.add('需设口令');
    } else if (requiresVault && !vaultUnlocked) {
      parts.add('待解锁');
    } else {
      parts.add('等待同步');
    }
    return parts.join(' · ');
  }
  if (!summary.enabled) {
    parts.add(requiresVault && !hasVault ? '需设口令' : '已关闭');
    return parts.join(' · ');
  }
  if (requiresVault && !hasVault) {
    parts.add('需设口令');
    return parts.join(' · ');
  }
  if (requiresVault && !vaultUnlocked) {
    parts.add('待解锁');
    return parts.join(' · ');
  }
  final statusText = switch (summary.status) {
    SyncStatus.upToDate =>
      summary.pendingCount > 0
          ? '${summary.pendingCount} 条待同步'
          : summary.lastSyncedAt != null
          ? '已同步 · ${cloudSyncFormatTime(summary.lastSyncedAt, now: now)}'
          : '已启用',
    SyncStatus.pending => '${summary.pendingCount} 条待同步',
    SyncStatus.needsCreation => '等待首次创建',
    SyncStatus.locationUnknown => '待确认云端目录',
    SyncStatus.unverified => '强制 WebVPN 暂无法直连',
    SyncStatus.failed => '同步失败',
    SyncStatus.conflict => '远端有冲突',
    SyncStatus.outcomeUnknown => '结果待核对',
  };
  parts.add(statusText);
  if (summary.strayCount > 0) {
    parts.add('发现 ${summary.strayCount} 个无关文件');
  }
  return parts.join(' · ');
}

/// 业务页单行弱提示条（仅在异常/待解锁/引导时显示）。
class CloudSyncWeakBanner extends StatelessWidget {
  const CloudSyncWeakBanner({
    super.key,
    required this.icon,
    required this.message,
    required this.onTap,
    this.actionLabel,
    this.warning = false,
    this.onDismiss,
    this.dismissKey,
  });

  final IconData icon;
  final String message;
  final VoidCallback onTap;
  final String? actionLabel;
  final bool warning;
  final VoidCallback? onDismiss;
  final Key? dismissKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = warning ? UbaaTheme.warning(colors) : colors.primary;
    final bg = warning
        ? colors.tertiaryContainer.withValues(alpha: .55)
        : colors.secondaryContainer.withValues(alpha: .6);
    final fg = warning
        ? colors.onTertiaryContainer
        : colors.onSecondaryContainer;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
      child: InkWell(
        borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(12, 8, onDismiss == null ? 12 : 4, 8),
          child: Row(
            children: [
              Icon(icon, size: 16, color: accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: fg),
                ),
              ),
              if (actionLabel case final label?) ...[
                const SizedBox(width: 8),
                Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ] else if (onDismiss == null)
                Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: colors.onSurfaceVariant,
                ),
              if (onDismiss case final dismiss?) ...[
                const SizedBox(width: 4),
                IconButton(
                  key: dismissKey,
                  onPressed: dismiss,
                  tooltip: '关闭',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  icon: Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 首页新机一键恢复横幅：仅在未开启同步且检测到云盘已有数据时展示。
class CloudSyncRestoreBanner extends StatelessWidget {
  const CloudSyncRestoreBanner({
    super.key,
    required this.onRestore,
    required this.onDismiss,
  });

  final VoidCallback onRestore;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      key: const ValueKey('home-cloud-sync-restore-banner'),
      margin: const EdgeInsets.only(bottom: 12),
      color: Color.alphaBlend(
        colors.primary.withValues(alpha: .08),
        colors.surfaceContainerLow,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
        side: BorderSide(color: colors.primary.withValues(alpha: .22)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: .14),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.cloud_download_outlined,
                color: colors.primary,
                size: 20,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '检测到云盘中的 UBAA 同步数据',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '一键恢复日程、偏好、AI 记忆与邮箱设置',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            TextButton(
              key: const ValueKey('home-cloud-sync-dismiss'),
              onPressed: onDismiss,
              child: const Text('暂不'),
            ),
            FilledButton.tonal(
              key: const ValueKey('home-cloud-sync-restore'),
              onPressed: onRestore,
              child: const Text('立即恢复'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 设置页「北航云盘同步」入口行。
class CloudSyncSettingsTile extends StatelessWidget {
  const CloudSyncSettingsTile({
    super.key,
    required this.service,
    required this.onTap,
    this.title = '北航云盘同步',
  });

  final CloudSyncService service;
  final VoidCallback onTap;
  final String title;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<CloudSyncSnapshot>(
        valueListenable: service,
        builder: (context, snapshot, _) {
          final colors = Theme.of(context).colorScheme;
          final health = summarizeCloudSync(snapshot);
          final dotColor = cloudSyncToneColor(health.tone, colors);
          return ListTile(
            key: const ValueKey('settings-cloud-sync'),
            leading: Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(
                  Icons.cloud_sync_outlined,
                  color: snapshot.masterEnabled
                      ? dotColor
                      : colors.onSurfaceVariant,
                ),
                if (snapshot.masterEnabled ||
                    health.tone == CloudSyncTone.warning)
                  Positioned(
                    right: -2,
                    top: -2,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: dotColor,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: colors.surfaceContainerLow,
                          width: 1.5,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            title: Text(title),
            subtitle: Text(
              health.subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: health.tone == CloudSyncTone.warning
                    ? dotColor
                    : colors.onSurfaceVariant,
              ),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: onTap,
          );
        },
      );
}
