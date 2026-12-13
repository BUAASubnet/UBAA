part of 'files_test.dart';

class _FileProposal extends _Assistant {
  _FileProposal(this.kind);
  final AiFileKind kind;
  final prompts = <String>[];
  bool authorized = true;
  AiFileOutcome? outcome;
  AiBusinessCriteria? criteria;
  late AiBusinessInteraction interaction;

  @override
  Stream<String> chat(
    String prompt, {
    required AiModelProfile expectedProfile,
    String? conversationId,
    int? authorizedRevision,
    AiTurnTools? tools,
  }) async* {
    expect(conversationId, isNull);
    expect(authorizedRevision, isNull);
    expect(tools?.agenda, isNull);
    expect(tools?.record, isNull);
    expect(tools!.decide, isNull);
    expect(tools.recall, isNull);
    prompts.add(prompt);
    interaction = tools.business!;
    final result = await interaction.files!(
      kind,
      () async => authorized,
      criteria: criteria,
    );
    outcome = result.outcome;
    yield result.summary;
  }
}

Future<void> _propose(
  WidgetTester tester,
  _FileProposal service,
  AiFileAccess access, {
  bool temporary = false,
  String? prompt,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: AiChatPage(service: service, files: access),
    ),
  );
  await tester.pumpAndSettle();
  if (temporary) await _tap(tester, '临时对话');
  await tester.tap(find.byTooltip('办理业务'));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byType(TextField),
    prompt ?? '请${service.kind.label}',
  );
  await tester.pump();
  await tester.tap(find.byTooltip('发送'));
  await tester.pumpAndSettle();
}

class _Trash extends _Drive {
  _Trash(this.rows);
  final List<List<String>> rows;
  int calls = 0;
  @override
  Future<BhpanPage> read(BhpanRead query) async {
    expect(query.view, BhpanReadView.recycle);
    final names = rows[calls < rows.length ? calls : rows.length - 1];
    calls++;
    return BhpanPage(
      items: [
        for (final (index, name) in names.indexed)
          BhpanItem(
            handle: '合成$index',
            name: name,
            kind: BhpanItemKind.file,
            scope: BhpanScope.recycle,
          ),
      ],
      range: BhpanListRange.unknown,
      route: ConnectionMode.direct,
      fetchedAt: DateTime(2026),
    );
  }
}

class _SeatMemory implements AiMemoryService {
  int reads = 0;
  @override
  Future<AiMemorySnapshot> read() async {
    reads++;
    return (
      enabled: true,
      items: [
        AiMemory(
          id: '1',
          kind: AiMemoryKind.preference,
          topic: '选座',
          text: '靠窗',
          updatedAt: DateTime(2026),
          inferred: false,
        ),
      ],
    );
  }

  @override
  dynamic noSuchMethod(Invocation call) => fail('不能修改个人记忆');
}

class _SeatProposal extends _FileProposal {
  _SeatProposal() : super(AiFileKind.spocSubmit);
  @override
  final _SeatMemory memories = _SeatMemory();
  @override
  Stream<String> chat(
    String prompt, {
    required AiModelProfile expectedProfile,
    String? conversationId,
    int? authorizedRevision,
    AiTurnTools? tools,
  }) async* {
    expect(tools!.business, isNotNull);
    yield '已结束';
  }
}

void _businessCases() {
  for (final temporary in [true, false]) {
    testWidgets('普通和临时会话界面都不能自行读取全量选座记忆：$temporary', (tester) async {
      final service = _SeatProposal()..full = true;
      await _propose(
        tester,
        service,
        AiFileAccess(isCurrent: () => true),
        prompt: '帮我挑个座位并预约',
        temporary: temporary,
      );
      expect(service.memories.reads, 0);
      expect(find.textContaining('靠窗'), findsNothing);
    });
  }
  for (final (reason, rows, expected) in [
    (
      '唯一子串',
      [
        ['实验报告备份'],
      ],
      <String>[],
    ),
    (
      '精确与子串共存',
      [
        ['实验报告备份', '实验报告'],
      ],
      ['合成1'],
    ),
    (
      '重核时出现同名',
      [
        ['实验报告'],
        ['实验报告', '实验报告'],
      ],
      <String>[],
    ),
    (
      '唯一精确',
      [
        ['实验报告'],
      ],
      ['合成0'],
    ),
  ]) {
    testWidgets('全权永久删除严格核对回收站文件：$reason', (tester) async {
      final service = _FileProposal(AiFileKind.bhpanDeleteForever)
        ..full = true
        ..criteria = const AiBusinessCriteria(terms: ['实验报告']);
      final targets = <String?>[];
      await _propose(
        tester,
        service,
        AiFileAccess(
          isCurrent: () => true,
          files: ShellFileInputs(bhpanService: _Trash(rows)),
          write: (m) async {
            targets.add(m.target);
            return const ActionResult(
              operation: WriteOperation.bhpan,
              success: true,
              message: '',
              bhpanReceipt: BhpanReceipt(),
            );
          },
        ),
        prompt: '永久删除「实验报告」',
      );
      expect(targets, isEmpty);
      if (reason != '唯一子串') {
        expect(find.textContaining('永久删除后无法找回'), findsOneWidget);
        await _tap(tester, '永久删除');
      }
      expect(targets, expected);
    });
  }
  testWidgets('全权永久删除取消后无写入，回执为取消', (tester) async {
    final service = _FileProposal(AiFileKind.bhpanDeleteForever)
      ..full = true
      ..criteria = const AiBusinessCriteria(terms: ['旧文档']);
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(bhpanService: _Drive()),
        write: (_) async => fail('取消不应删除文件'),
      ),
    );
    await _tap(tester, '取消');
    expect(service.outcome, AiFileOutcome.cancelled);
  });
  testWidgets('单项上传不能借系统多选扩为整批，释放全部文件', (tester) async {
    final service = _FileProposal(AiFileKind.printUpload)
      ..full = true
      ..criteria = const AiBusinessCriteria();
    final printer = _Printer();
    var released = 0;
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          cloudPrintService: CloudPrintAccess(
            service: printer,
            pickFiles: () async => [
              for (final name in ['甲', '乙'])
                PrintSource(
                  path: 'fixture',
                  name: name,
                  release: () async {
                    released++;
                  },
                ),
            ],
          ),
        ),
      ),
    );
    expect(printer.calls, 0);
    expect(released, 2);
    expect(service.outcome, AiFileOutcome.skipped);
  });
  testWidgets('单项删除不能扩大成整组扫描件', (tester) async {
    final service = _FileProposal(AiFileKind.scanDelete)
      ..full = true
      ..criteria = const AiBusinessCriteria(terms: ['Scan202601010000_9.pdf']);
    final printer = _Scanner();
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          cloudPrintService: CloudPrintAccess(service: printer),
        ),
      ),
    );
    expect(printer.deleted, isFalse);
    expect(service.outcome, AiFileOutcome.skipped);
  });
  for (final id in ['合成1', '过期编号']) {
    testWidgets('上一轮回收站条目只允许重核后的原编号：$id', (tester) async {
      final service = _FileProposal(AiFileKind.bhpanDeleteForever)
        ..full = true
        ..criteria = AiBusinessCriteria(
          reference: (parent: '', id: id, title: '实验报告'),
        );
      final targets = <String?>[];
      await _propose(
        tester,
        service,
        AiFileAccess(
          isCurrent: () => true,
          files: ShellFileInputs(
            bhpanService: _Trash([
              ['其它', '实验报告'],
            ]),
          ),
          write: (m) async {
            targets.add(m.target);
            return const ActionResult(
              operation: WriteOperation.bhpan,
              success: true,
              message: '',
              bhpanReceipt: BhpanReceipt(),
            );
          },
        ),
        prompt: '永久删除第二项',
      );
      expect(targets, isEmpty);
      if (id == '合成1') await _tap(tester, '永久删除');
      expect(targets, id == '合成1' ? ['合成1'] : isEmpty);
      expect(find.text('其它'), findsNothing);
    });
  }
  testWidgets('作业课程名不能替代作业标题，也不应触发选文件', (tester) async {
    final service = _FileProposal(AiFileKind.spocSubmit)
      ..full = true
      ..criteria = const AiBusinessCriteria(terms: ['课程']);
    var picked = 0;
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        readAssignments: (id) async => _assignment(id),
        assignments: AssignmentDetailAccess(
          pickFile: () async {
            picked++;
            return null;
          },
          submit: (_, _, _) async => fail('目标错误'),
        ),
      ),
      prompt: '提交名为「课程」的作业',
    );
    expect(picked, 0);
  });
  testWidgets('全权明确作业也须核对文件并确认，重读后只提交一笔', (tester) async {
    final service = _FileProposal(AiFileKind.spocSubmit)
      ..full = true
      ..criteria = const AiBusinessCriteria(terms: ['实验一']);
    var sent = 0, reads = 0;
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        readAssignments: (id) async {
          reads++;
          return _assignment(id);
        },
        assignments: AssignmentDetailAccess(
          pickFile: () async =>
              SpocSubmitFile(path: '/fixture/doc.pdf', name: '附件.pdf'),
          submit: (action, path, name) async {
            sent++;
            expect(action.assignmentId, 'a');
            return const ActionResult(
              operation: WriteOperation.spocSubmitAssignment,
              success: true,
              message: '',
              spocReceipt: SpocSubmitReceipt(fileId: 'f', fileName: '附件.pdf'),
            );
          },
        ),
      ),
    );
    expect(sent, 0);
    await _tap(tester, '确认提交');
    expect(sent, 1);
    expect(reads, greaterThanOrEqualTo(3));
    expect(find.text('确认提交'), findsNothing);
  });
  for (final mode in ['逐条', '撤权', '记录变化', '扩展名']) {
    testWidgets('本轮限定作业只接力一次，$mode', (tester) async {
      final service = _FileProposal(AiFileKind.spocSubmit)
        ..full = mode != '逐条'
        ..criteria = const AiBusinessCriteria(terms: ['实验一']);
      var picked = 0, sent = 0, released = 0;
      await _propose(
        tester,
        service,
        AiFileAccess(
          isCurrent: () => true,
          readAssignments: (id) async =>
              _assignment(id, count: mode == '记录变化' ? picked : 0),
          assignments: AssignmentDetailAccess(
            pickFile: () async {
              picked++;
              if (mode == '撤权') service.authorized = false;
              return SpocSubmitFile(
                path: '/fixture/local',
                name: mode == '扩展名' ? '合成.docx' : '合成.pdf',
                release: () async {
                  released++;
                },
              );
            },
            submit: (action, path, name) async {
              sent++;
              return const ActionResult(
                operation: WriteOperation.spocSubmitAssignment,
                success: true,
                message: '',
                spocReceipt: SpocSubmitReceipt(fileId: 'f', fileName: '合成.pdf'),
              );
            },
          ),
        ),
      );
      expect(picked, 1);
      expect(sent, 0);
      expect(find.text('选择要提交的作业'), findsNothing);
      if (mode == '逐条' || mode == '记录变化') {
        await _tap(tester, '确认提交');
        expect(sent, mode == '逐条' ? 1 : 0);
      }
      expect(released, 1);
    });
  }
  testWidgets('全权按名称恢复云盘文件，派发前重新读取目标', (tester) async {
    final service = _FileProposal(AiFileKind.bhpanRestore)
      ..full = true
      ..criteria = const AiBusinessCriteria(terms: ['旧文档']);
    final sent = <BhpanMutation>[];
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(bhpanService: _Drive()),
        write: (mutation) async {
          sent.add(mutation);
          return const ActionResult(
            operation: WriteOperation.bhpan,
            success: true,
            message: '',
            bhpanReceipt: BhpanReceipt(),
          );
        },
      ),
    );
    expect(sent.single.target, 'trash');
    expect(find.text('立即恢复'), findsNothing);
  });
  for (final mode in ['正常', '撤销', '取消', '未知', '拒绝']) {
    testWidgets('单次提议直达本机作业，目标与文件不回传：$mode', (tester) async {
      final service = _FileProposal(AiFileKind.spocSubmit)..full = mode != '取消';
      var sent = 0, released = 0;
      await _propose(
        tester,
        service,
        AiFileAccess(
          isCurrent: () => true,
          readAssignments: (id) async => _assignment(id),
          assignments: AssignmentDetailAccess(
            pickFile: () async => SpocSubmitFile(
              path: '/fixture/local.pdf',
              name: '报告.pdf',
              release: () async {
                released++;
              },
            ),
            submit: (action, path, name) async {
              sent++;
              expect(
                (action.assignmentId, path, name),
                ('a', '/fixture/local.pdf', '报告.pdf'),
              );
              if (mode == '拒绝') {
                return const ActionResult(
                  operation: WriteOperation.spocSubmitAssignment,
                  success: false,
                  message: '已拒绝',
                  issue: UiError(
                    code: UbaaErrorCode.businessRejected,
                    title: '已拒绝',
                    message: '提交被拒绝',
                  ),
                );
              }
              return ActionResult(
                operation: WriteOperation.spocSubmitAssignment,
                success: true,
                message: '',
                spocReceipt: mode == '未知'
                    ? null
                    : const SpocSubmitReceipt(fileId: 'f', fileName: '回执.pdf'),
              );
            },
          ),
        ),
        temporary: mode == '正常',
      );
      expect(find.text('选择要提交的作业'), findsOneWidget);
      expect(find.text('文件办理'), findsNothing);
      await _tap(tester, '实验一');
      expect(sent, 0);
      if (mode == '撤销') service.authorized = false;
      await _tap(tester, mode == '取消' ? '取消' : '确认提交');
      expect(sent, mode == '取消' || mode == '撤销' ? 0 : 1);
      expect(released, 1);
      if (mode == '正常') expect(find.textContaining('回执.pdf'), findsOneWidget);
      await _tap(tester, '返回助手');
      expect(service.outcome, switch (mode) {
        '正常' => AiFileOutcome.completed,
        '撤销' => AiFileOutcome.skipped,
        '未知' => AiFileOutcome.unknown,
        '拒绝' => AiFileOutcome.failed,
        _ => AiFileOutcome.cancelled,
      });
      expect(service.prompts, ['请提交 SPOC 文件作业']);
      expect(find.textContaining('报告.pdf'), findsNothing);
      expect(find.textContaining('回执.pdf'), findsNothing);
      expect(find.textContaining('实验一'), findsNothing);
      final result = tester
          .widgetList<SelectableText>(find.byType(SelectableText))
          .map((t) => t.data ?? '')
          .join();
      expect(
        result,
        contains(switch (mode) {
          '正常' => '已提交',
          '撤销' => '已变化',
          '未知' => '结果未知',
          '拒绝' => '办理未完成',
          _ => '已取消',
        }),
      );
      if (mode != '正常') expect(result, isNot(contains('已提交')));
    });
  }
  testWidgets('全权恢复也须明确点操作按钮，不能点文件名就提交', (tester) async {
    final service = _FileProposal(AiFileKind.bhpanRestore)..full = true;
    final sent = <BhpanMutation>[];
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(bhpanService: _Drive()),
        write: (request) async {
          sent.add(request);
          return const ActionResult(
            operation: WriteOperation.bhpan,
            success: true,
            message: '',
            bhpanReceipt: BhpanReceipt(),
          );
        },
      ),
    );
    await _tap(tester, '旧文档');
    expect(sent, isEmpty);
    await _tap(tester, '立即恢复');
    expect(sent.single.kind, BhpanMutationKind.restore);
    expect(sent.single.target, 'trash');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('已恢复'), findsOneWidget);
    expect(find.textContaining('旧文档'), findsNothing);
    expect(service.prompts, hasLength(1));
  });
  testWidgets('账号切换关闭删除确认和办理页，不执行删除', (tester) async {
    final service = _FileProposal(AiFileKind.scanDelete)..full = true;
    final scanner = _Scanner();
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          cloudPrintService: CloudPrintAccess(service: scanner),
        ),
      ),
    );
    await _tap(tester, 'Scan202601010000_9.pdf');
    expect(find.text('删除'), findsOneWidget);
    service.authorized = false;
    service.interaction.dismiss!();
    await tester.pumpAndSettle();
    expect(find.text('删除'), findsNothing);
    expect(find.byType(AiFilesPage), findsNothing);
    expect(scanner.ids, isEmpty);
  });
  testWidgets('全权云盘上传仍需明确交付，系统选择文件后可取消', (tester) async {
    final service = _FileProposal(AiFileKind.bhpanUpload)..full = true;
    var released = 0;
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          bhpanService: pan.Files(),
          onPickBhpanFile: () async => BhpanLocalFile(
            path: '/fixture/private',
            name: '本机.pdf',
            release: () async {
              released++;
            },
          ),
        ),
        write: (_) async => fail('选取文件不等于提交'),
      ),
    );
    await _tap(tester, '选择此文件夹');
    expect(find.textContaining('本机.pdf'), findsOneWidget);
    expect(find.text('上传'), findsOneWidget);
    await _tap(tester, '取消');
    await _tap(tester, '返回助手');
    expect(released, 1);
    expect(service.prompts, ['请上传到云盘']);
    expect(find.textContaining('本机.pdf'), findsNothing);
    expect(find.textContaining('已取消'), findsOneWidget);
  });
  testWidgets('未提供平台能力时不展示通用菜单或假回执', (tester) async {
    final service = _FileProposal(AiFileKind.printUpload);
    await _propose(tester, service, AiFileAccess(isCurrent: () => true));
    expect(find.textContaining('不支持'), findsOneWidget);
    expect(service.prompts, hasLength(1));
    expect(find.text('文件办理'), findsNothing);
  });
}
