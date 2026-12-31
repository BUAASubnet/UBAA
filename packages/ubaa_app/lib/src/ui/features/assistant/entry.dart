import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/loading.dart' show LoadingGlyph;
import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import '../../theme.dart' show UbaaTheme;
import '../../write_callbacks.dart' show YgdkPhotoPicker;
import 'assistant_shell.dart';
import 'chat.dart';
import 'chat_session.dart';
import 'controls.dart';
import 'memories.dart';
import 'page_scope.dart';
import 'settings.dart';

/// 只在已绑定账号的主界面提供助手入口。
class AssistantEntry extends StatefulWidget {
  const AssistantEntry({
    required this.service,
    required this.child,
    this.device,
    this.pickImage,
    this.pickFile,
    this.pickDownload,
    this.previewFile,
    this.scan,
    this.onTaskLogin,
    this.loadCgyyDefaults,
    this.saveCgyyDefaults,
    this.pickSportPhoto,
    this.captureSportPhoto,
    this.onOpened,
    this.onTurnFinished,
    super.key,
  });
  final AiService service;
  final AiImagePicker? pickImage;
  final AiFilePicker? pickFile;
  final AiFileDownloadPicker? pickDownload;
  final AiFileDownloadPicker? previewFile;
  final AssistantShell? Function()? device;
  final Widget child;
  final AiBusinessScan? scan;
  final void Function(BuildContext, AiTaskAuthentication)? onTaskLogin;
  final Future<CgyyReservationDefaults?> Function()? loadCgyyDefaults;
  final Future<void> Function(CgyyReservationDefaults)? saveCgyyDefaults;
  final YgdkPhotoPicker? pickSportPhoto;
  final YgdkPhotoPicker? captureSportPhoto;
  final VoidCallback? onOpened;
  final AssistantTurnObserver? onTurnFinished;

  static bool isAvailable(BuildContext context) =>
      context.findAncestorStateOfType<_AssistantEntryState>() != null;

  static AssistantChatSession? sessionOf(BuildContext context) =>
      context.findAncestorStateOfType<_AssistantEntryState>()?._pages.session;

  static void openChat(BuildContext context, {String draft = ''}) => context
      .findAncestorStateOfType<_AssistantEntryState>()
      ?.open(draft: draft);

  /// 手机端顶栏右上角胶囊入口：未配置新用户保持高亮可见，主动关闭后隐藏。
  static Widget? headerButton(BuildContext context, {Key? key}) {
    final target = _resolveEntry(context);
    if (target == null) return null;
    return _AssistantEntrySurface(
      target: target,
      builder: (context, status) => _AssistantHeaderPill(
        key: key,
        status: status,
        onPressed: target.onPressed,
      ),
    );
  }

  /// 宽屏侧边栏常驻入口：收起态为圆角图标按钮，展开态为带快捷键提示的胶囊按钮。
  static Widget? railButton(
    BuildContext context, {
    required bool extended,
    Key? key,
  }) {
    final target = _resolveEntry(context);
    if (target == null) return null;
    return _AssistantEntrySurface(
      target: target,
      builder: (context, status) => _AssistantRailAction(
        key: key,
        extended: extended,
        status: status,
        onPressed: target.onPressed,
      ),
    );
  }

  static _AssistantEntryTarget? _resolveEntry(BuildContext context) {
    final controls = AssistantControls.maybeOf(context);
    final entry = context.findAncestorStateOfType<_AssistantEntryState>();
    if (entry != null) {
      return _AssistantEntryTarget(
        enabled: true,
        session: entry._pages.session,
        onPressed: entry.open,
      );
    }
    if (controls == null || controls.entryHidden) return null;
    return _AssistantEntryTarget(
      enabled: false,
      session: null,
      onPressed: () => AssistantControls.promptEnable(
        context,
        onEnabled: () => AssistantEntry.openChat(context),
      ),
    );
  }

  static void openSettings(BuildContext context) => context
      .findAncestorStateOfType<_AssistantEntryState>()
      ?.open(settings: true);

  static void openMemories(BuildContext context) =>
      context.findAncestorStateOfType<_AssistantEntryState>()?._openMemories();

  static void openSetup(BuildContext context, {VoidCallback? onReady}) =>
      context.findAncestorStateOfType<_AssistantEntryState>()?._setup(
        onReady: onReady,
      );

  @override
  State<AssistantEntry> createState() => _AssistantEntryState();
}

final class _AssistantEntryTarget {
  const _AssistantEntryTarget({
    required this.enabled,
    required this.session,
    required this.onPressed,
  });

  final bool enabled;
  final AssistantChatSession? session;
  final VoidCallback onPressed;
}

final class _AssistantEntryStatus {
  const _AssistantEntryStatus({
    required this.enabled,
    required this.running,
    required this.waiting,
  });

  final bool enabled;
  final bool running;
  final bool waiting;

  String get label => waiting
      ? '待确认'
      : running
      ? '回复中'
      : 'AI 助手';

  String get tooltip => !enabled
      ? '开启 UBAA 助手'
      : waiting
      ? 'UBAA 助手等待确认'
      : '打开 UBAA 助手';
}

class _AssistantEntrySurface extends StatelessWidget {
  const _AssistantEntrySurface({required this.target, required this.builder});

  final _AssistantEntryTarget target;
  final Widget Function(BuildContext context, _AssistantEntryStatus status)
  builder;

  @override
  Widget build(BuildContext context) {
    final session = target.session;
    if (session == null) {
      return builder(
        context,
        _AssistantEntryStatus(
          enabled: target.enabled,
          running: false,
          waiting: false,
        ),
      );
    }
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => builder(
        context,
        _AssistantEntryStatus(
          enabled: target.enabled,
          running: session.busy,
          waiting: session.waitingForUser,
        ),
      ),
    );
  }
}

Widget _assistantEntryIcon(
  _AssistantEntryStatus status, {
  required Color foreground,
  required double iconSize,
  required double spinnerSize,
}) {
  if (status.waiting) {
    return Icon(Icons.notifications_active_outlined, size: iconSize);
  }
  if (status.running) {
    return LoadingGlyph(dimension: spinnerSize, color: foreground);
  }
  return Icon(Icons.auto_awesome, size: iconSize);
}

class _AssistantHeaderPill extends StatelessWidget {
  const _AssistantHeaderPill({
    super.key,
    required this.status,
    required this.onPressed,
  });

  final _AssistantEntryStatus status;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final bg = status.waiting ? colors.primary : colors.primaryContainer;
    final fg = status.waiting ? colors.onPrimary : colors.onPrimaryContainer;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Tooltip(
        message: status.tooltip,
        excludeFromSemantics: true,
        child: FilledButton.tonalIcon(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 36),
            tapTargetSize: MaterialTapTargetSize.padded,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            shape: const StadiumBorder(),
            elevation: 0,
            backgroundColor: bg,
            foregroundColor: fg,
            side: status.waiting
                ? BorderSide.none
                : BorderSide(color: colors.primary.withValues(alpha: 0.2)),
            textStyle: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          icon: _assistantEntryIcon(
            status,
            foreground: fg,
            iconSize: 16,
            spinnerSize: 14,
          ),
          label: Text(status.label, maxLines: 1, softWrap: false),
        ),
      ),
    );
  }
}

class _AssistantRailAction extends StatelessWidget {
  const _AssistantRailAction({
    super.key,
    required this.extended,
    required this.status,
    required this.onPressed,
  });

  final bool extended;
  final _AssistantEntryStatus status;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final bg = status.waiting ? colors.primary : colors.primaryContainer;
    final fg = status.waiting ? colors.onPrimary : colors.onPrimaryContainer;
    final side = status.waiting
        ? BorderSide.none
        : BorderSide(color: colors.primary.withValues(alpha: 0.2));
    if (!extended) {
      return IconButton(
        tooltip: status.tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          minimumSize: const Size(56, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
          ),
          backgroundColor: bg,
          foregroundColor: fg,
          side: side,
        ),
        icon: _assistantEntryIcon(
          status,
          foreground: fg,
          iconSize: 22,
          spinnerSize: 18,
        ),
      );
    }
    final showShortcut =
        status.enabled &&
        !status.running &&
        !status.waiting &&
        !uiIsTouchPlatform(context);
    final shortcut = theme.platform == TargetPlatform.macOS ? '⌘K' : 'Ctrl+K';
    return Tooltip(
      message: status.tooltip,
      excludeFromSemantics: true,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
          side: side,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: IconTheme(
                data: IconThemeData(color: fg),
                child: Row(
                  children: [
                    _assistantEntryIcon(
                      status,
                      foreground: fg,
                      iconSize: 18,
                      spinnerSize: 16,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        status.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: fg,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (showShortcut) ...[
                      const SizedBox(width: 8),
                      MediaQuery.withClampedTextScaling(
                        maxScaleFactor: 1.3,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: fg.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            child: Text(
                              shortcut,
                              maxLines: 1,
                              softWrap: false,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: fg.withValues(alpha: 0.85),
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AssistantEntryState extends State<AssistantEntry> {
  late final _pages = AssistantPageScope(
    widget.service,
    onTurnFinished: widget.onTurnFinished,
  );
  bool _available = false;
  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(AssistantEntry oldWidget) {
    super.didUpdateWidget(oldWidget);
    final rebound = !identical(oldWidget.service, widget.service);
    if (!rebound) return;
    _available = false;
    // 此时宿主正在构建，等本帧结束后再通知 Navigator 中的页面。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _pages.rebind(widget.service);
    });
    _refreshAvailability();
  }

  @override
  void initState() {
    super.initState();
    _refreshAvailability();
  }

  Future<void> _refreshAvailability() async {
    final service = widget.service;
    AiModelProfile? profile;
    try {
      profile = (await service.profiles()).firstOrNull;
    } on AiException {
      profile = null;
    }
    if (mounted && service == widget.service) {
      setState(() => _available = profile != null);
    }
  }

  Future<void> _setup({VoidCallback? onReady}) async {
    final service = widget.service;
    final route = ModalRoute.of(context);
    bool current() =>
        mounted &&
        identical(service, widget.service) &&
        route?.isCurrent == true;
    if (!current()) return;
    final ready = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _pages.page((current) => AiSetupPage(service: current)),
      ),
    );
    if (ready != true || !current()) return;
    await _refreshAvailability();
    if (current() && _available) {
      if (onReady != null) {
        onReady();
      } else {
        await open();
      }
    }
  }

  Future<void> _openMemories() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _pages.page(
          (service) => AiMemoriesPage(
            service: service.memories,
            generation: _pages.lifetime,
          ),
        ),
      ),
    );
  }

  Future<void> open({bool settings = false, String draft = ''}) async {
    if (!settings) {
      _pages.session.prepareEntry();
      widget.onOpened?.call();
    }
    final page = _pages.page(
      (service) => settings
          ? AiSettingsPage(service: service)
          : AiChatPage(
              pickImage: widget.pickImage,
              pickFile: widget.pickFile,
              pickDownload: widget.pickDownload,
              previewFile: widget.previewFile,
              pages: _pages,
              service: service,
              initialDraft: draft,
              device: widget.device,
              scan: widget.scan,
              onTaskLogin: widget.onTaskLogin,
              loadCgyyDefaults: widget.loadCgyyDefaults,
              saveCgyyDefaults: widget.saveCgyyDefaults,
              pickSportPhoto: widget.pickSportPhoto,
              captureSportPhoto: widget.captureSportPhoto,
            ),
    );
    final link = await Navigator.of(context).push<AssistantLink>(
      MaterialPageRoute<AssistantLink>(builder: (_) => page),
    );
    if (mounted) {
      if (ModalRoute.isCurrentOf(context) == true) link?.open();
      await _refreshAvailability();
    }
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.keyK, meta: true): open,
      const SingleActivator(LogicalKeyboardKey.keyK, control: true): open,
    },
    child: widget.child,
  );
}
