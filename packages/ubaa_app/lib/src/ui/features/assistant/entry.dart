import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';

import '../../write_callbacks.dart' show YgdkPhotoPicker;
import 'chat.dart';
import 'assistant_shell.dart';
import 'page_scope.dart';
import 'settings.dart';

/// 只在已绑定账号的主界面提供助手入口。
class AssistantEntry extends StatefulWidget {
  const AssistantEntry({
    required this.service,
    required this.child,
    this.device,
    this.pickImage,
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
  final AssistantShell? Function()? device;
  final Widget child;
  final AiBusinessScan? scan;
  final void Function(BuildContext, AiTaskAuthentication)? onTaskLogin;
  final Future<CgyyReservationDefaults?> Function()? loadCgyyDefaults;
  final Future<void> Function(CgyyReservationDefaults)? saveCgyyDefaults;
  final YgdkPhotoPicker? pickSportPhoto;
  final YgdkPhotoPicker? captureSportPhoto;

  static Widget home(BuildContext context) {
    final entry = context.findAncestorStateOfType<_AssistantEntryState>();
    if (entry == null) return const SizedBox.shrink();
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
                leading: const Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: Icon(Icons.auto_awesome_outlined),
                ),
                hintText: '问问 UBAA 助手',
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
  }

  static Future<void> refreshAvailability(BuildContext context) async {
    await context
        .findAncestorStateOfType<_AssistantEntryState>()
        ?._refreshAvailability();
  }

  static void openSettings(BuildContext context) => context
      .findAncestorStateOfType<_AssistantEntryState>()
      ?.open(settings: true);

  static void openSetup(BuildContext context) =>
      context.findAncestorStateOfType<_AssistantEntryState>()?._setup();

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

  Future<void> _setup() async {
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
    if (current() && _available) await open();
  }

  Future<void> open({bool settings = false, String draft = ''}) async {
    final phone = !settings && MediaQuery.sizeOf(context).shortestSide < 600;
    final page = _pages.page(
      (service) => settings
          ? AiSettingsPage(service: service)
          : AiChatPage(
              pickImage: widget.pickImage,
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
              allowHalfScreen: phone,
            ),
    );
    final link = await Navigator.of(context).push<AssistantLink>(
      phone
          ? PageRouteBuilder<AssistantLink>(
              opaque: false,
              barrierColor: Colors.black38,
              barrierDismissible: false,
              barrierLabel: MaterialLocalizations.of(
                context,
              ).modalBarrierDismissLabel,
              pageBuilder: (_, _, _) => page,
              transitionsBuilder: (_, animation, _, child) =>
                  FadeTransition(opacity: animation, child: child),
            )
          : MaterialPageRoute<AssistantLink>(builder: (_) => page),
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
