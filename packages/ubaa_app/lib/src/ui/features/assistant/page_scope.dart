import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/dialogs/scope_boundary.dart';
import 'chat_session.dart';

/// 入口与它推入 Navigator 的页面分属不同子树。同号换绑只刷新服务，
/// 入口销毁才移除本次会话的页面，不触及叠在上面的其他业务路由。
final class AssistantPageScope {
  AssistantPageScope(AiService service, {AssistantTurnObserver? onTurnFinished})
    : _service = ValueNotifier(service),
      session = AssistantChatSession(service, onTurnFinished: onTurnFinished);

  final ValueNotifier<AiService> _service;
  final AssistantChatSession session;
  final _lifetime = ValueNotifier(0);

  ValueListenable<int> get lifetime => _lifetime;

  void rebind(AiService service) {
    session.rebind(service);
    _service.value = service;
  }

  Widget page(
    Widget Function(AiService) build, {
    ValueNotifier<int>? lifetime,
  }) => UiScopeBoundary(
    generation: lifetime ?? _lifetime,
    child: ValueListenableBuilder(
      valueListenable: _service,
      builder: (_, service, _) => build(service),
    ),
  );

  void dispose() {
    session.dispose();
    _lifetime.value++;
    _lifetime.dispose();
    _service.dispose();
  }
}
