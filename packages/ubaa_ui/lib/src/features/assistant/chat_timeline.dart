part of 'chat.dart';

extension _Timeline on _AiChatPageState {
  VoidCallback? _openOriginal(AiGuideCommand command) {
    if (_busy || widget.device?.call()?.destination(command) == null) {
      return null;
    }
    final owner = widget.service;
    return () {
      if (!mounted ||
          _busy ||
          !identical(owner, widget.service) ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final link = widget.device?.call()?.destination(command);
      if (link != null) _leaveFor(link);
    };
  }

  Widget _timeline() => LayoutBuilder(
    builder: (context, constraints) {
      final count = _turns.length + _restored.length;
      return Stack(
        children: [
          NotificationListener<ScrollUpdateNotification>(
            onNotification: (event) {
              if (event.depth == 0) _away.value = event.metrics.pixels > 80;
              return false;
            },
            child: ListView.builder(
              controller: _scroll,
              reverse: true,
              keyboardDismissBehavior: _dismissKeyboard,
              padding: EdgeInsets.symmetric(
                horizontal: UbaaTheme.pagePadding(constraints.maxWidth),
                vertical: 12,
              ),
              itemCount: count,
              itemBuilder: (context, index) {
                final i = count - index - 1;
                if (i < _restored.length) return _historyMessage(i);
                final turn = _turns[i - _restored.length];
                if (turn != _active) return _line(turn);
                return ValueListenableBuilder(
                  valueListenable: _chunks,
                  builder: (_, _, _) => _line(turn),
                );
              },
            ),
          ),
          Positioned(
            right: 12,
            bottom: 6,
            child: ValueListenableBuilder(
              valueListenable: _away,
              builder: (_, away, _) => away
                  ? IconButton.filledTonal(
                      tooltip: '回到底部',
                      onPressed: () => _scroll.jumpTo(0),
                      icon: const Icon(Icons.arrow_downward),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ],
      );
    },
  );

  Widget _historyMessage(int index) {
    final message = _restored[index];
    // 只有当前轮持有执行状态。历史没有回执卡也可能已经提交。
    if (message.fromUser) return AiChatPrompt(message.text);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (message.text.isNotEmpty)
          AiChatMessage(
            model: '助手',
            answer: message.text,
            generating: false,
            stopped: false,
          ),
        for (final (cardIndex, card) in message.cards.indexed)
          ChatHistoryCard(
            key: ValueKey((
              widget.service,
              _profile,
              _conversationId,
              _preview!.revision,
              index,
              cardIndex,
            )),
            card: card,
            identity: (
              conversationId: _conversationId!,
              revision: _preview!.revision,
              turn: _indices[index]!,
              card: cardIndex,
            ),
            service: widget.service,
            profile: _busy || _profileError != null ? null : _profile,
            openOriginal: _openOriginal,
          ),
      ],
    );
  }

  Widget _line(AiChatTurn turn) {
    final live = _active == turn;
    final task = turn.task;
    Widget prompt(String text) =>
        turn.replayable ? _prompt(text) : AiChatPrompt(text);
    return Column(
      key: ObjectKey(turn),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (task == null)
          ..._legacyMessages(turn, live, prompt)
        else ...[
          prompt(turn.prompt),
          ...turn.resultCards(
            availablePlan: _availablePlan,
            onSelect: _profile == null || _busy
                ? null
                : (selection) => _send(_profile!, selection: selection),
          ),
          ChatTaskPanel(
            turn: turn,
            active: live,
            onAnswer: (event, respond) => _consume(turn, event, respond),
            onLogin: (event) => _login(turn, event),
            openOriginal: _openOriginal,
            onSettings: _busy ? null : _settings,
          ),
          if (turn.explanation.isNotEmpty)
            AiChatMessage(
              model: turn.model,
              answer: turn.explanation.toString(),
              generating: false,
              stopped: false,
            ),
        ],
        if (!_busy && _profile != null) ...[
          ?_nextPage(turn),
          if (_profileError == null && turn == _turns.last && turn.replayable)
            _recovery(turn),
        ],
      ],
    );
  }

  // 旧办理和无法分流的组合没有领域标记，由用户在宿主实际开放的页面中选择。
  Widget? _nextPage(AiChatTurn turn) {
    final task = turn.task;
    final stop = task?.finish?.stop;
    final unresolved = task?.receipts.values.where(
      (item) =>
          item.status == AiTaskWriteStatus.unknown ||
          item.status == AiTaskWriteStatus.possiblySent,
    );
    if (unresolved != null &&
        unresolved.isNotEmpty &&
        unresolved.every(
          (item) => _openOriginal(chatActionPage(item.kind)) != null,
        )) {
      return null;
    }
    final check =
        unresolved?.isNotEmpty == true ||
        task?.inFlight == true ||
        stop == AiTaskStop.unknown ||
        stop == AiTaskStop.pending ||
        turn.receipt == AiAgendaStatus.unknown ||
        turn.tools.needsCheck;
    if (!check && stop != AiTaskStop.unsupported && turn.error == null) {
      return null;
    }
    if (turn.receipt == AiAgendaStatus.unknown) {
      final open = _openOriginal(AiGuideCommand.agenda);
      if (open != null) {
        return TextButton(onPressed: open, child: const Text('核对状态'));
      }
    }
    final links = widget.device?.call()?.links.values ?? widget.links;
    if (links.isEmpty) return null;
    final owner = widget.service;
    return Align(
      alignment: Alignment.centerLeft,
      child: PopupMenuButton<AssistantLink>(
        tooltip: '选择业务页面',
        onSelected: (link) {
          if (mounted &&
              !_busy &&
              identical(owner, widget.service) &&
              ModalRoute.isCurrentOf(context) == true) {
            _leaveFor(link);
          }
        },
        itemBuilder: (_) => [
          for (final link in links)
            PopupMenuItem(
              value: link,
              child: UiScopeBoundary(
                generation: _scope,
                child: Row(
                  children: [
                    Icon(link.icon),
                    const SizedBox(width: 8),
                    Flexible(child: Text(link.label)),
                  ],
                ),
              ),
            ),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.open_in_new, size: 18),
              const SizedBox(width: 6),
              Text(check ? '核对状态' : '去原页办理'),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _legacyMessages(
    AiChatTurn turn,
    bool live,
    Widget Function(String) prompt,
  ) {
    return turn.messages(
      context,
      active: live,
      question: prompt,
      availablePlan: _availablePlan,
      onSelect: _profile == null || _busy
          ? null
          : (selection) => _send(_profile!, selection: selection),
    );
  }

  Widget _recovery(AiChatTurn turn) {
    final task = turn.task;
    final failed =
        turn.error != null ||
        task?.finish?.error != null ||
        task?.finish?.stop == AiTaskStop.failed;
    return Wrap(
      spacing: 8,
      children: [
        if (failed)
          TextButton.icon(
            onPressed: () => _askAgain(turn.prompt),
            icon: const Icon(Icons.edit_outlined),
            label: const Text('编辑后重试'),
          ),
        if (failed)
          TextButton(onPressed: _settings, child: const Text('检查模型服务')),
        if (!_temporary && turn.error != null)
          TextButton(
            onPressed: () => _temporaryDraft(turn),
            child: const Text('改用临时对话'),
          ),
      ],
    );
  }
}
