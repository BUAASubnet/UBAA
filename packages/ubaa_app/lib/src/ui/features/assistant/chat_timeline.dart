part of 'chat.dart';

extension _Timeline on _AiChatPageState {
  VoidCallback? _openOriginal(String command) {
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

  void _recording(AiRecordingPoint point) {
    final revision = _scope.value;
    final owner = widget.service;
    final shell = widget.device?.call();
    bool current() =>
        mounted &&
        revision == _scope.value &&
        identical(widget.service, owner) &&
        ModalRoute.isCurrentOf(context) == true &&
        shell?.current() == true;
    unawaited(openRecording(_feedbackContext, point, shell, _scope, current));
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
              key: ValueKey(_sessionKey),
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
                      style: IconButton.styleFrom(
                        elevation: 3,
                        shadowColor: Theme.of(context).shadowColor,
                      ),
                      onPressed: _toBottom,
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
            onRecording: _recording,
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

  Future<bool> _undoAgenda(String agendaId) async {
    final access = widget.device?.call()?.agendaAccess;
    final service = access?.service;
    if (service == null) return false;
    try {
      await service.delete(
        agendaId,
        AgendaEditScope.all,
        null,
        agendaTime(campusDate(DateTime.now())),
      );
      access?.onChanged?.call();
      return true;
    } on Object catch (error) {
      if (mounted) {
        UbaaFeedback.showError(
          _feedbackContext,
          error is UiError ? error.message : '撤销失败，请在日程页手动删除。',
          error,
        );
      }
      return false;
    }
  }

  Future<void> _openMailComposeFromApproval(AiMailDraftProposal draft) async {
    final access = widget.device?.call()?.mailAccess;
    if (access == null || !mounted) return;
    final req = draft.request;
    final initialFrom = req.from?.trim().isNotEmpty == true
        ? req.from!.trim()
        : (draft.sender.trim().isNotEmpty ? draft.sender.trim() : null);
    final initialRequest = initialFrom == req.from
        ? req
        : MailComposeRequest(
            from: initialFrom,
            fromName: req.fromName,
            to: req.to,
            cc: req.cc,
            subject: req.subject,
            body: req.body,
            replyToTarget: req.replyToTarget,
            replyAll: req.replyAll,
            attachments: req.attachments,
          );
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => UiScopeBoundary(
          generation: _scope,
          child: MailComposePage(
            access: access,
            bindingEpoch: draft.bindingEpoch,
            initialFrom: initialFrom,
            initialRequest: initialRequest,
            title: draft.send ? '修改并发送邮件' : '修改邮件草稿',
          ),
        ),
      ),
    );
  }

  Widget _line(AiChatTurn turn) {
    final live = _active == turn;
    final task = turn.task;
    Widget prompt(String text) => turn.replayable
        ? _prompt(text, images: turn.images, files: turn.files)
        : AiChatPrompt(text, images: turn.images, files: turn.files);
    return Column(
      key: ObjectKey(turn),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        prompt(turn.prompt),
        if (task != null && task.hasTrace)
          ActivityTraceBar(
            key: ValueKey((turn, 'trace')),
            task: task,
            active: live,
            hasAnswer: turn.explanation.isNotEmpty,
            elapsed: turn.elapsed.elapsed,
            model: turn.model,
            openOriginal: _openOriginal,
            onRecording: _recording,
          ),
        if (task == null) ?turn.tools.status(context, live),
        if (task == null || turn.explanation.isNotEmpty)
          AiChatMessage(
            model: turn.model,
            answer: turn.explanation.toString(),
            generating:
                live &&
                task?.pending == null &&
                (turn.explanation.isNotEmpty || turn.cards.isEmpty),
            stopped: turn.stopped,
            error: task == null ? turn.error : null,
            errorIssueId: task == null ? turn.errorIssueId : null,
          ),
        ...turn.resultCards(),
        if (task != null)
          ChatTaskPanel(
            turn: turn,
            active: live,
            onAnswer: (event, respond) => _consume(turn, event, respond),
            onLogin: (event) => _login(turn, event),
            openOriginal: _openOriginal,
            onUndoAgenda: widget.device?.call()?.agendaAccess.service == null
                ? null
                : _undoAgenda,
            pickFile: widget.pickFile,
            pickDownload: widget.pickDownload,
            previewFile: widget.previewFile,
            onRetainLocalFile: (file) => _session.retainLocalFiles([file]),
            onOpenMailCompose: widget.device?.call()?.mailAccess == null
                ? null
                : (draft) => unawaited(_openMailComposeFromApproval(draft)),
          ),
        if (!_busy && _profile != null) ...[
          ?_nextPage(turn),
          if (_profileError == null && turn == _turns.last && turn.replayable)
            _recovery(turn),
        ],
      ],
    );
  }

  static List<String> _ledgerCommands(AiLedgerReceipt item) =>
      switch (item.tool) {
        'spaces_book_or_cancel' => const ['venues'],
        'library_renew' => const ['loans'],
        'agenda_manage' || 'agenda_overlay' => const ['agenda'],
        'campus_exercise_checkin' => const ['ygdk'],
        'files_manage_drive' || 'files_manage_share' => const ['drive'],
        'files_manage_print' => const ['printing'],
        'files_submit_assignment' => const ['spoc'],
        'mail_compose' => const ['mail'],
        'academic_action' => const ['boya', 'evaluation'],
        _ => const [],
      };

  // 有具体目标可定位时直达原页或缩小到对应业务页，否则仅列出宿主开放的业务页面。
  Widget? _nextPage(AiChatTurn turn) {
    final task = turn.task;
    final stop = task?.finish?.stop;
    final unresolved =
        task?.ledger.values.where((item) => item.attention).toList() ?? [];
    final check =
        unresolved.isNotEmpty ||
        task?.inFlight == true ||
        stop == AiTaskStop.unknown ||
        stop == AiTaskStop.pending ||
        turn.tools.needsCheck;
    if (!check && stop != AiTaskStop.unsupported && turn.error == null) {
      return null;
    }
    final shell = widget.device?.call();
    if (shell == null) return null;

    List<String> targetedCommands() {
      if (unresolved.isEmpty) return const [];
      final commands = <String>{};
      for (final item in unresolved) {
        final mapped = _ledgerCommands(item);
        if (mapped.isEmpty) return const [];
        for (final command in mapped) {
          if (shell.destination(command) != null) {
            commands.add(command);
          }
        }
      }
      return commands.toList(growable: false);
    }

    final targeted = targetedCommands();
    if (targeted.length == 1) {
      final open = _openOriginal(targeted.single);
      if (open != null) {
        return Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: open,
            icon: const Icon(Icons.open_in_new, size: 18),
            label: const Text('核对状态'),
          ),
        );
      }
    }
    final links = targeted.isNotEmpty
        ? [for (final command in targeted) ?shell.destination(command)]
        : shell.businessLinks;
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
      ],
    );
  }
}
