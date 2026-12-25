import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';

import '../../write_callbacks.dart' show YgdkPhotoPicker;
import 'assistant_shell.dart';
import 'chat.dart';
import 'chat_session.dart';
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

  static bool isAvailable(BuildContext context) =>
      context.findAncestorStateOfType<_AssistantEntryState>() != null;

  static AssistantChatSession? sessionOf(BuildContext context) =>
      context.findAncestorStateOfType<_AssistantEntryState>()?._pages.session;

  static void prepareEntry(BuildContext context) => context
      .findAncestorStateOfType<_AssistantEntryState>()
      ?._pages
      .session
      .prepareEntry();

  static void openChat(BuildContext context, {String draft = ''}) => context
      .findAncestorStateOfType<_AssistantEntryState>()
      ?.open(draft: draft);

  static Widget? buildEmbeddedChat(
    BuildContext context, {
    required VoidCallback onBack,
    required ValueChanged<AssistantLink> onNavigateLink,
  }) => context.findAncestorStateOfType<_AssistantEntryState>()?._embeddedChat(
    onBack: onBack,
    onNavigateLink: onNavigateLink,
  );

  static Widget home(BuildContext context) {
    final entry = context.findAncestorStateOfType<_AssistantEntryState>();
    if (entry == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: entry._pages.session,
      builder: (context, _) {
        final session = entry._pages.session;
        final waiting = session.waitingForUser;
        final running = session.busy;
        final hint = waiting
            ? 'UBAA 助手等待确认'
            : running
            ? 'UBAA 助手正在回复…'
            : '问问 UBAA 助手';
        final leading = waiting
            ? Icon(
                Icons.notifications_active_outlined,
                color: Theme.of(context).colorScheme.primary,
              )
            : running
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.auto_awesome_outlined);
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SearchBar(
                    elevation: const WidgetStatePropertyAll(0),
                    backgroundColor: WidgetStatePropertyAll(
                      Theme.of(context).colorScheme.surfaceContainerHigh,
                    ),
                    leading: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: leading,
                    ),
                    hintText: hint,
                    readOnly: true,
                    onTap: entry.open,
                    trailing: [
                      IconButton(
                        tooltip: '打开 UBAA 助手',
                        onPressed: entry.open,
                        icon: const Icon(Icons.arrow_forward),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static Future<void> refreshAvailability(BuildContext context) async {
    await context
        .findAncestorStateOfType<_AssistantEntryState>()
        ?._refreshAvailability();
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

class _AssistantEntryState extends State<AssistantEntry> {
  late final _pages = AssistantPageScope(widget.service);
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

  Widget _embeddedChat({
    required VoidCallback onBack,
    required ValueChanged<AssistantLink> onNavigateLink,
  }) => _pages.page(
    (service) => AiChatPage(
      pickImage: widget.pickImage,
      pickFile: widget.pickFile,
      pickDownload: widget.pickDownload,
      previewFile: widget.previewFile,
      pages: _pages,
      service: service,
      device: widget.device,
      scan: widget.scan,
      onTaskLogin: widget.onTaskLogin,
      loadCgyyDefaults: widget.loadCgyyDefaults,
      saveCgyyDefaults: widget.saveCgyyDefaults,
      pickSportPhoto: widget.pickSportPhoto,
      captureSportPhoto: widget.captureSportPhoto,
      onBack: onBack,
      onNavigateLink: onNavigateLink,
    ),
  );

  Future<void> open({bool settings = false, String draft = ''}) async {
    if (!settings) _pages.session.prepareEntry();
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
