import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../agenda/view.dart' show AgendaNoticeScope;
import '../cgyy/access.dart';
import '../ygdk/access.dart';
import 'chat.dart';
import 'assistant_shell.dart';
import 'page_scope.dart';
import 'settings.dart';
import 'suggestions.dart';

/// 只在已绑定账号的主界面提供助手，导航与日程使用同一模型服务。
class AssistantEntry extends StatefulWidget {
  const AssistantEntry({
    required this.service,
    required this.child,
    this.device,
    this.pickImage,
    this.scan,
    this.onTaskLogin,
    this.cgyy = const CgyyDetailAccess(),
    this.sport = const YgdkDetailAccess(),
    super.key,
  });
  final AiService service;
  final AiImagePicker? pickImage;
  final AssistantShell? Function()? device;
  final Widget child;
  final AiBusinessScan? scan;
  final void Function(BuildContext, AiTaskAuthentication)? onTaskLogin;
  final CgyyDetailAccess cgyy;
  final YgdkDetailAccess sport;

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
  AgendaNoticeTarget? _target;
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
    _target = null;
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
      // 临时无法访问安全存储时，日程仍可手动新建，助手页面提供具体错误和重试。
      profile = null;
    }
    if (mounted && service == widget.service) {
      final recipient = profile;
      setState(
        () => _target = recipient == null
            ? null
            : (
                profile: recipient,
                extract: (notice) =>
                    service.draft(notice, expectedProfile: recipient),
              ),
      );
    }
  }

  void _ask(String draft) {
    if (mounted && _target != null && ModalRoute.isCurrentOf(context) == true) {
      open(draft: draft);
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
    if (current() && _target != null) await open();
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
              cgyy: widget.cgyy,
              sport: widget.sport,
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
    child: AgendaNoticeScope(
      extractNotice: _target,
      child: AssistantSuggestions(
        onAsk: _target == null ? null : _ask,
        child: widget.child,
      ),
    ),
  );
}
