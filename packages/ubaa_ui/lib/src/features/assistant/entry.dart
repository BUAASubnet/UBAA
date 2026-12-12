import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../agenda/view.dart' show AgendaNoticeScope;
import '../ygdk/access.dart';
import 'chat.dart';
import 'files.dart';
import 'guide.dart';
import 'settings.dart';
import 'suggestions.dart';

/// 只在已绑定账号的主界面提供助手，导航与日程使用同一模型服务。
class AssistantEntry extends StatefulWidget {
  const AssistantEntry({
    required this.service,
    this.courseHub,
    required this.child,
    this.links,
    this.files,
    this.location,
    this.scan,
    this.sport = const YgdkDetailAccess(),
    super.key,
  });
  final AiService service;
  final CourseHubSnapshot Function()? courseHub;
  final Widget child;
  final List<AssistantLink> Function()? links;
  final Future<AiBusinessLocation?> Function()? location;
  final AiBusinessScan? scan;
  final YgdkDetailAccess sport;
  final AiFileAccess? files;

  static Widget home(BuildContext context) {
    final entry = context.findAncestorStateOfType<_AssistantEntryState>();
    if (entry == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: SearchBar(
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
        ),
      ),
    );
  }

  static Widget settings(BuildContext context) {
    final entry = context.findAncestorStateOfType<_AssistantEntryState>();
    if (entry == null) return const SizedBox.shrink();
    return ListTile(
      leading: const Icon(Icons.auto_awesome_outlined),
      title: const Text('模型服务'),
      subtitle: const Text('配置 UBAA 助手的模型、密钥和操作权限'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => entry.open(settings: true),
    );
  }

  @override
  State<AssistantEntry> createState() => _AssistantEntryState();
}

class _AssistantEntryState extends State<AssistantEntry> {
  AgendaNoticeTarget? _target;

  @override
  void didUpdateWidget(AssistantEntry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service == widget.service) return;
    _target = null;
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

  Future<void> open({bool settings = false, String draft = ''}) async {
    final service = widget.service;
    final phone = !settings && MediaQuery.sizeOf(context).shortestSide < 600;
    final page = settings
        ? AiSettingsPage(service: service, courseHub: widget.courseHub)
        : AiChatPage(
            service: service,
            courseHub: widget.courseHub,
            initialDraft: draft,
            files: widget.files,
            location: widget.location,
            scan: widget.scan,
            sport: widget.sport,
            allowHalfScreen: phone,
            links: widget.links?.call() ?? const [],
          );
    final link = await Navigator.of(context).push<AssistantLink>(
      phone
          ? PageRouteBuilder<AssistantLink>(
              opaque: false,
              barrierColor: Colors.black38,
              pageBuilder: (_, _, _) => page,
              transitionsBuilder: (_, animation, _, child) =>
                  FadeTransition(opacity: animation, child: child),
            )
          : MaterialPageRoute<AssistantLink>(builder: (_) => page),
    );
    if (mounted && service == widget.service) {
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
