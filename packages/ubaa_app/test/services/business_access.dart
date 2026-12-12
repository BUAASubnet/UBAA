part of 'assistant_business_test.dart';

class _Model implements BridgeAiTurn {
  _Model(this.file);
  final bool file;
  int proposals = 0;
  @override
  Future<BridgeAiBusiness> bindBusiness({required String prompt}) async {
    expect(prompt, file ? '提交文件作业' : '请续借我 12/20 到期的图书');
    proposals++;
    return file ? BridgeAiBusiness.spocSubmit : BridgeAiBusiness.loanRenew;
  }

  @override
  void cancel() {}
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不应使用普通对话、资料或历史');
}

void _accessTests() {
  _businessAccess(file: false);
  _businessAccess(file: true);
}

void _businessAccess({required bool file}) {
  for (final mode in ['账号切换', '撤销全部权限', '更换服务', '停止办理', '正常']) {
    test('${file ? '文件' : '续借'}办理时$mode：只认本轮账号、服务、权限和任务', () async {
      final accounts = await savedAccounts() as SecureLocalAccountStore;
      final id = (await accounts.read())!.account!.id;
      final store = AiProfileStore(accounts.materials, id);
      final client = FakeBridgeSessionClient();
      client.remoteDynamicData[const LibraryLoansKey()] = const [
        LibraryLoan(id: 'a', title: '合成', canRenewTimes: 1),
      ];
      final stub = _Model(file);
      var submissions = 0;
      final writes = _Writes();
      final service = AccountAssistant(
        store,
        configDir: '/fixture',
        business: AssistantBusiness(
          client,
          writes,
          ihome: () => null,
          report: (_) {},
        ),
        open:
            ({
              required baseUrl,
              required model,
              required apiKey,
              required binding,
            }) async => stub,
      );
      addTearDown(service.dispose);
      AiProfile profile(String id, bool full) => AiProfile(
        id: id,
        name: '服务',
        baseUrl: 'https://example.invalid',
        model: 'test',
        apiKey: 'demo',
        fullAccess: full,
      );
      await store.save(profile('', true));
      final selected = (await service.profiles()).single;
      expect(selected.fullAccess, isTrue);
      final reached = Completer<void>();
      final release = Completer<void>();
      final stream = service.chat(
        file ? '提交文件作业' : '请续借我 12/20 到期的图书',
        expectedProfile: selected,
        tools: AiTurnTools(
          onCard: (_) => fail('不经模型转述'),
          business: AiBusinessInteraction(
            files: (kind, current) async {
              expect(file, isTrue);
              expect(kind, AiFileKind.spocSubmit);
              expect(await current(), isTrue);
              reached.complete();
              await release.future;
              if (!await current()) return '已取消';
              submissions++;
              return '已提交作业';
            },
            choose: (r) async {
              expect(file, isFalse);
              expect(r.submit, isTrue);
              reached.complete();
              await release.future;
              return 0;
            },
            confirm: (_, _) async => fail('全部权限只需一次目标选择'),
          ),
        ),
      );
      final results = <String>[];
      final done = Completer<void>();
      final sub = stream.listen(
        results.add,
        onDone: done.complete,
        onError: done.completeError,
      );
      await Future.any([reached.future, done.future]);
      expect(reached.isCompleted, isTrue);
      switch (mode) {
        case '账号切换':
          await SecureLocalAccountStore(
            accounts.materials,
          ).retain('fixture-b', retainSession: true);
        case '撤销全部权限':
          await store.save(profile(selected.id, false));
        case '更换服务':
          await store.save(profile('', true));
        case '停止办理':
          await sub.cancel();
      }
      release.complete();
      if (mode != '停止办理') await done.future;
      expect(stub.proposals, 1);
      expect(writes.sent, hasLength(!file && mode == '正常' ? 1 : 0));
      expect(submissions, file && mode == '正常' ? 1 : 0);
      if (mode == '正常') {
        expect(results.single, contains(file ? '已提交作业' : '合成日期'));
      }
    });
  }
}
