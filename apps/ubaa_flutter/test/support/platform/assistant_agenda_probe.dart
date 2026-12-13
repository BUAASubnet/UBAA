part of 'stream_sink_probe_live.dart';

void _agendaProbe() {
  test('原生聊天经 AgendaService 修改和删除本机事项，回执、历史、拒绝和重放一致', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa_actions_');
    addTearDown(() => dir.delete(recursive: true));
    final accounts = await savedAccounts();
    final alias = (await accounts.read())!.account!.id;
    final session = AppSession(
      configDir: dir.path,
      bridge: FakeBridgeAdapter(),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.setAssistantEnabled(true);
    final assistant = session.assistant!;
    await assistant.save(
      const AiModelProfile(
        id: '',
        name: '合成',
        baseUrl: 'https://example.invalid',
        model: 'demo',
      ),
      'fixture',
    );
    final profile = (await assistant.profiles()).single;
    final client = LiveBridgeSessionClient(
      await BridgeClient.open(configDir: dir.path),
      configDir: dir.path,
      accountId: alias,
    );
    addTearDown(client.dispose);
    final service = AgendaService(client.agendaBackend);
    addTearDown(service.dispose);
    await service.openAccount(alias);
    session.store.agendaService = service;
    var changes = 0;
    session.store.onExternalAgendaChanged = () => changes++;
    final now = agendaTime(campusDate(DateTime.now()));
    final item = await service.create(
      AgendaDraft(
        content: AgendaContent(
          kind: AgendaKind.event,
          title: '复习',
          allDay: false,
          start: agendaTime(DateTime.utc(2027, 2, 9, 14)),
          end: agendaTime(DateTime.utc(2027, 2, 9, 15)),
        ),
        exdates: [],
      ),
      now,
    );
    final id = await assistant.createConversation('合成', serviceId: profile.id);
    var sessionKey = Object();
    final receipts = <AiAgendaStatus>[];
    var confirmations = 0;
    var detach = false;
    Future<String> ask(
      int n,
      String prompt, {
      bool temporary = false,
      AiStudySelection? selection,
    }) => assistant
        .chat(
          prompt,
          expectedProfile: profile,
          conversationId: temporary ? null : id,
          tools: AiTurnTools(
            onCard: (_) {},
            agenda: AiAgendaTurn(
              session: sessionKey,
              selection: selection,
              number: n,
              confirm: (before, after) async {
                confirmations++;
                if (detach) session.store.agendaService = null;
                return n != 1;
              },
              onReceipt: (status, _) => receipts.add(status),
            ),
          ),
        )
        .join();
    const shift = '把2027-02-09的复习日程推迟一小时';
    expect(await ask(1, shift), contains('已拒绝'));
    expect(changes, 0);
    expect(await ask(2, shift), contains('15:00'));
    expect(agendaValue((await service.get(item.id))!.content.start)!.hour, 15);
    await expectLater(ask(2, shift), throwsA(isA<AiException>()));
    expect(changes, 1);
    expect((await assistant.messages(id)).messages.length, 4);
    detach = true;
    await expectLater(ask(3, shift), throwsA(isA<AiException>()));
    expect((await assistant.messages(id)).messages.length, 4);
    expect(changes, 1);
    detach = false;
    session.store.agendaService = service;
    await expectLater(
      ask(4, shift, selection: (cardId: '别的会话', numbers: [1])),
      throwsA(isA<AiException>()),
    );
    expect(changes, 1);
    expect((await assistant.messages(id)).messages.length, 4);
    expect(await ask(1, shift, temporary: true), contains('已拒绝'));
    await expectLater(
      ask(1, shift, temporary: true),
      throwsA(isA<AiException>()),
    );
    // 新临时会话的编号独立，不能沿用上一页的收据或重放状态。
    sessionKey = Object();
    expect(await ask(1, shift, temporary: true), contains('已拒绝'));
    expect(await ask(2, '取消2027-02-09的复习日程', temporary: true), contains('已删除'));
    expect((await assistant.messages(id)).messages.length, 4);
    expect(changes, 2);
    final preview = await assistant.messages(id);
    final peer = await BridgeAiHistory.open(
      configDir: dir.path,
      accountId: alias,
    );
    addTearDown(peer.dispose);
    await peer.authorize(id: id, service: 'other', revision: preview.revision);
    await expectLater(
      assistant
          .chat(
            '不应发送',
            expectedProfile: profile,
            conversationId: id,
            authorizedRevision: preview.revision,
          )
          .drain<void>(),
      throwsA(
        isA<AiException>().having((e) => e.message, '提示', contains('重新预览')),
      ),
    );
    expect((await assistant.conversations()).single.serviceId, 'other');
    await assistant.clearLocalData();
    expect(await peer.list(), isEmpty);
    expect(await assistant.profiles(), isEmpty);
    expect(confirmations, 6);
    expect(receipts, [
      AiAgendaStatus.declined,
      AiAgendaStatus.applied,
      AiAgendaStatus.declined,
      AiAgendaStatus.declined,
      AiAgendaStatus.applied,
    ]);
  });
}
