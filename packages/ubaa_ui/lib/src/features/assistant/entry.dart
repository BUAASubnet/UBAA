import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import 'follow_up.dart';
import '../agenda/view.dart' show AgendaNoticeScope;
import '../ygdk/access.dart';
import 'chat.dart';
import 'files.dart';
import 'guide.dart';
import 'guide_shell.dart';
import 'page_scope.dart';
import 'settings.dart';
import 'suggestions.dart';

/// 只在已绑定账号的主界面提供助手，导航与日程使用同一模型服务。
class AssistantEntry extends StatefulWidget {
  const AssistantEntry({
    required this.service,
    this.courseHub,
    this.reminders,
    required this.child,
    this.links,
    this.files,
    this.device,
    this.scan,
    this.sport = const YgdkDetailAccess(),
    super.key,
  });
  final AiService service;
  final StudyReminderScope? reminders;
  final GuideShell? Function()? device;
  final CourseHubSnapshot Function()? courseHub;
  final Widget child;
  final List<AssistantLink> Function()? links;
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
                  if (entry._goals case final goals?)
                    ListenableBuilder(
                      listenable: goals,
                      builder: (context, _) => IconButton(
                        tooltip: '目标跟进',
                        onPressed: entry._openGoals,
                        icon: Badge.count(
                          count: goals.goals.length,
                          isLabelVisible: goals.goals.isNotEmpty,
                          child: const Icon(Icons.notifications_none),
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: '打开 UBAA 助手',
                    onPressed: entry.open,
                    icon: const Icon(Icons.arrow_forward),
                  ),
                ],
              ),
              if (entry._goals case final goals?)
                ListenableBuilder(
                  listenable: goals,
                  builder: (context, _) {
                    final item = goals.goals.firstOrNull;
                    if (item == null) return const SizedBox.shrink();
                    return TextButton.icon(
                      icon: const Icon(Icons.flag_outlined),
                      label: Text(goalStep(item, goals.today)),
                      onPressed: entry._openGoals,
                    );
                  },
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
  late final _pages = AssistantPageScope(widget.service);
  AgendaNoticeTarget? _target;
  final _goalOwner = ValueNotifier(0);
  GoalFollowUp? _goals;
  bool _showingGoals = false;

  void _bindGoals() {
    _goals?.dispose();
    final scope = widget.reminders;
    _goals = scope == null
        ? null
        : GoalFollowUp(scope, widget.service.memories, _openGoals, _preview);
  }

  void _preview() {
    final model = _goals;
    if (!mounted || model == null || !model.current || _showingGoals) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('有目标待跟进'),
        action: SnackBarAction(
          label: '查看目标',
          onPressed: () {
            if (model.current && model.goals.isNotEmpty) _openGoals();
          },
        ),
      ),
    );
  }

  Future<void> _openGoals() async {
    final model = _goals;
    if (!mounted || model == null || !model.current || _showingGoals) return;
    _showingGoals = true;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _pages.page((_) {
          final current = _goals;
          if (current == null || current.scope.owner != model.scope.owner) {
            return const SizedBox.shrink();
          }
          return GoalFollowUpPage(model: current, courseHub: widget.courseHub);
        }, lifetime: _goalOwner),
      ),
    );
    _showingGoals = false;
  }

  @override
  void dispose() {
    _goalOwner.value++;
    _goalOwner.dispose();
    _pages.dispose();
    _goals?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(AssistantEntry oldWidget) {
    super.didUpdateWidget(oldWidget);
    final ownerChanged = oldWidget.reminders?.owner != widget.reminders?.owner;
    if (ownerChanged) _goalOwner.value++;
    final rebound = !identical(oldWidget.service, widget.service);
    if (ownerChanged || rebound) _bindGoals();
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
    _bindGoals();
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
    final phone = !settings && MediaQuery.sizeOf(context).shortestSide < 600;
    final page = _pages.page(
      (service) => settings
          ? AiSettingsPage(service: service, courseHub: widget.courseHub)
          : AiChatPage(
              pages: _pages,
              service: service,
              courseHub: widget.courseHub,
              initialDraft: draft,
              files: widget.files,
              device: widget.device,
              scan: widget.scan,
              sport: widget.sport,
              allowHalfScreen: phone,
              links: widget.links?.call() ?? const [],
            ),
    );
    final link = await Navigator.of(context).push<AssistantLink>(
      phone
          ? PageRouteBuilder<AssistantLink>(
              opaque: false,
              barrierColor: Colors.black38,
              barrierDismissible: uiIsTouchPlatform(context),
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
