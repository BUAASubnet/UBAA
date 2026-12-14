part of 'files_test.dart';

const _driveSuccess = ActionResult(
  operation: WriteOperation.bhpan,
  success: true,
  message: '',
  bhpanReceipt: BhpanReceipt(),
);

class _Slides implements ClassroomSlideExportSession {
  @override
  int get failedCount => 0;
  @override
  final items = [
    for (var i = 0; i < 2; i++)
      ClassroomSlideExportItem(
        index: i,
        offsetMs: i * 5000,
        imageUrl: '',
        thumbUrl: '',
        isAvailable: true,
        width: 1,
        height: 1,
        byteLen: 68,
        isIclassSignin: i == 0,
        hasOtherQr: false,
        isDarkBlank: false,
        duplicateOfNext: false,
      ),
  ];
  List<int>? selected;
  bool closed = false;
  @override
  Future<void> dispose() async {
    closed = true;
  }

  @override
  Future<Uint8List?> readPreviewBytes(int index) async => _samplePng;
  @override
  Future<ClassroomSlidePdfReceipt?> exportPdf(
    List<int> selectedIndices, {
    required String suggestedFileName,
    void Function(ClassroomSlideExportProgress progress)? onProgress,
  }) async {
    selected = selectedIndices;
    return const ClassroomSlidePdfReceipt(pageCount: 1, byteLen: 45);
  }
}

class _Destination implements BhpanDownloadDestination {
  @override
  String get path => 'fixture';
  @override
  bool get overwrite => false;
  bool delivered = false, discarded = false;
  @override
  Future<void> discard() async {
    discarded = true;
  }

  @override
  Future<void> deliver(bool Function() current) async {
    delivered = current();
  }
}

class _SharedLibrary extends pan.Files {
  @override
  Future<BhpanPage> read(BhpanRead query) async {
    if (query.view == BhpanReadView.roots &&
        query.root == BhpanRootKind.shared) {
      return pan.page(const [
        BhpanItem(
          handle: 'shared',
          name: '合成共享库',
          kind: BhpanItemKind.folder,
          scope: BhpanScope.personal,
        ),
      ]);
    }
    return super.read(query);
  }
}

class _Pan extends pan.Files {
  final downloads = <(List<String>, String, String, bool)>[];
  @override
  Future<BhpanDownloadReceipt> download(
    List<String> handles,
    String name,
    String path,
    bool overwrite,
    BhpanTransferTask transfer,
  ) async {
    downloads.add((handles, name, path, overwrite));
    return const BhpanDownloadReceipt(bytes: 83, batch: false);
  }
}

class _Folder implements PrintDownloadFolder {
  bool closed = false;
  @override
  Future<void> close() async {
    closed = true;
  }

  @override
  Future<String> saveFrom(
    String name,
    Future<void> Function(String) write,
    bool Function() current,
  ) async {
    if (!current()) throw StateError('失效');
    await write('fixture');
    return '合并后.pdf';
  }

  @override
  Future<String> save(String name, Uint8List bytes, bool Function() current) =>
      throw StateError('必须流式保存');
}

class _LongScan extends _Scanner {
  @override
  Future<List<PrintDocument>> documents({required bool scans}) async => [
    for (var n = 1; n <= 20; n++)
      PrintDocument(
        id: '$n',
        name: 'Scan202601010000_${n}_9.pdf',
        date: '20260101',
        time: '1030${n.toString().padLeft(2, '0')}',
        expired: false,
      ),
  ];
}

class _Scanner extends _Printer {
  @override
  Future<void> scanToFile(String id, String outputPath) async {
    ids.addAll([id, outputPath]);
  }

  final ids = <String>[];
  bool deleted = false;
  @override
  Future<Uint8List> scan(String id) async {
    ids.add(id);
    return _samplePng;
  }

  @override
  Future<List<PrintDocument>> documents({required bool scans}) async => [
    for (final n in [2, 1])
      PrintDocument(
        id: '$n',
        name: 'Scan202601010000_${n}_9.pdf',
        date: '20260101',
        time: '10300$n',
        expired: false,
      ),
    const PrintDocument(
      id: '3',
      name: '过期.pdf',
      date: '20250101',
      time: '090009',
      expired: true,
    ),
  ];
  @override
  Future<void> scanPdfToFile(List<String> selected, String outputPath) async {
    ids.addAll(selected);
    ids.add(outputPath);
  }

  @override
  Future<List<UiError?>> delete(
    List<String> selected, {
    required bool scans,
  }) async {
    deleted = scans;
    ids.addAll(selected);
    return const [
      null,
      UiError(
        code: UbaaErrorCode.permissionDenied,
        title: '不能删除',
        message: '权限不足',
      ),
    ];
  }
}

void _platformCases() {
  testWidgets('整组 20 页扫描件删除前可以核对最后一页并取消', (tester) async {
    final printer = _LongScan();
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          cloudPrintService: CloudPrintAccess(service: printer),
        ),
      ),
    );
    await _tap(tester, '删除扫描件');
    await _tap(tester, 'Scan202601010000_9.pdf');
    expect(find.textContaining('20_9.pdf'), findsOneWidget);
    await _tap(tester, '取消');
    expect(printer.ids, isEmpty);
  });
  testWidgets('云盘上传等待选文件时权限变化，只释放授权', (tester) async {
    final service = _Assistant()..full = true;
    final sent = <BhpanMutation>[];
    var released = 0;
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          bhpanService: pan.Files(),
          onPickBhpanFile: () async {
            service.full = false;
            return BhpanLocalFile(
              path: 'fixture',
              name: '不应显示.pdf',
              release: () async {
                released++;
              },
            );
          },
        ),
        write: (request) async {
          sent.add(request);
          return const ActionResult(
            operation: WriteOperation.bhpan,
            success: true,
            message: '',
          );
        },
      ),
      service: service,
    );
    await _tap(tester, '上传到云盘');
    await _tap(tester, '选择此文件夹');
    expect(sent, isEmpty);
    expect(released, 1);
    expect(find.textContaining('不应显示'), findsNothing);
    expect(find.textContaining('已变化'), findsOneWidget);
  });
  testWidgets('云打印从扫描组逐页预览，只读当前页且不含过期记录', (tester) async {
    final printer = _Scanner();
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          cloudPrintService: CloudPrintAccess(service: printer),
        ),
      ),
    );
    await _tap(tester, '预览扫描件');
    expect(find.text('过期.pdf'), findsNothing);
    await _tap(tester, 'Scan202601010000_9.pdf');
    expect(printer.ids, ['1']);
    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();
    expect(printer.ids, ['1', '2']);
    expect(printer.deleted, isFalse);
  });
  testWidgets('切换文档库后仅用新文档库给出的文件夹句柄', (tester) async {
    final drive = _SharedLibrary();
    final writes = <BhpanMutation>[];
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(bhpanService: drive),
        write: (request) async {
          writes.add(request);
          return _driveSuccess;
        },
      ),
      service: _Assistant()..full = true,
    );
    await _tap(tester, '新建云盘文件夹');
    await tester.tap(find.byTooltip('切换文档库'));
    await tester.pumpAndSettle();
    await _tap(tester, '共享文档库');
    await _tap(tester, '合成共享库');
    await _tap(tester, '选择此文件夹');
    await tester.enterText(find.byType(TextField), '期末');
    await _tap(tester, '继续');
    expect(writes, isEmpty);
    await _tap(tester, '新建');
    expect(writes.single.target, 'shared');
    expect(writes.single.name, '期末');
    expect(find.textContaining('已新建文件夹'), findsOneWidget);
  });
  testWidgets('助手只选回放，沿用课堂的签到过滤和导出回执', (tester) async {
    final classroom = await ClassroomFixture.load();
    final slides = _Slides();
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => true,
        assignments: AssignmentDetailAccess(
          classroom: classroom.access(
            exportSlides: (items, {onProgress}) async => slides,
          ),
        ),
      ),
    );
    await _tap(tester, '导出课堂 PPT');
    await _tap(tester, classroom.course.name);
    expect(find.text('第二周直播'), findsNothing);
    await _tap(tester, '第一周回放');
    expect(classroom.catalogCalls, [classroom.kcid]);
    expect(classroom.sessionCalls, [(classroom.data.courseId, '201')]);
    expect(slides.selected, isNull);
    await _tap(tester, '导出 PDF');
    expect(slides.selected, [1]);
    expect(slides.closed, isTrue);
    expect(find.text('已导出 1 页 PDF'), findsOneWidget);
  });
  testWidgets('云盘下载只使用目录内选中的句柄和系统保存位置', (tester) async {
    final drive = _Pan();
    final destination = _Destination();
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          bhpanService: drive,
          onPickBhpanDownload: (name, current) async => destination,
        ),
      ),
    );
    await _tap(tester, '下载云盘文件');
    await _tap(tester, '选择此文件夹');
    await _tap(tester, '报告.txt');
    expect(drive.downloads.single.$1, ['file']);
    expect(drive.downloads.single.$3, 'fixture');
    expect(destination.delivered, isTrue);
    expect(destination.discarded, isTrue);
    expect(find.textContaining('83 B'), findsOneWidget);
  });
  for (final full in [true, false]) {
    testWidgets('云盘上传使用一份本地授权，全权=$full，超时不重放', (tester) async {
      final sent = <BhpanMutation>[];
      var released = 0;
      await _open(
        tester,
        AiFileAccess(
          isCurrent: () => true,
          files: ShellFileInputs(
            bhpanService: pan.Files(),
            onPickBhpanFile: () async => BhpanLocalFile(
              path: 'fixture',
              name: '材料.pdf',
              release: () async {
                released++;
              },
            ),
          ),
          write: (request) async {
            sent.add(request);
            throw const UiError(
              code: UbaaErrorCode.timeout,
              title: '超时',
              message: '超时',
            );
          },
        ),
        service: _Assistant()..full = full,
      );
      await _tap(tester, '上传到云盘');
      await _tap(tester, '课程资料');
      await _tap(tester, '选择此文件夹');
      expect(sent, isEmpty);
      await _tap(tester, '上传');
      expect(sent.single.target, 'folder');
      expect(sent.single.source?.path, 'fixture');
      expect(released, 1);
      expect(find.textContaining('结果未知'), findsOneWidget);
    });
  }
  testWidgets('分享设置和本地目标都来自正式表单，取消最终确认不写入', (tester) async {
    final sent = <BhpanMutation>[];
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(bhpanService: pan.Files()),
        write: (request) async {
          sent.add(request);
          return const ActionResult(
            operation: WriteOperation.bhpan,
            success: true,
            message: '',
          );
        },
      ),
    );
    await _tap(tester, '创建云盘分享');
    await _tap(tester, '选择此文件夹');
    await _tap(tester, '报告.txt');
    await _tap(tester, '创建链接');
    expect(find.textContaining('报告.txt'), findsOneWidget);
    await _tap(tester, '取消');
    expect(sent, isEmpty);
    expect(find.text('已取消'), findsOneWidget);
  });
  testWidgets('指定个人根目录和名称后只确认一次，不再选目录或输入名称', (tester) async {
    final confirmations = <String>[];
    final sent = <BhpanMutation>[];
    final service = _FileProposal(AiFileKind.bhpanCreateFolder)
      ..full = true
      ..criteria = AiBusinessCriteria(
        folder: '根目录',
        newName: '期末复习',
        confirmPrepared: (text) async {
          expect(sent, isEmpty);
          confirmations.add(text);
          return true;
        },
      );
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(bhpanService: pan.Files()),
        write: (request) async {
          sent.add(request);
          return _driveSuccess;
        },
      ),
    );
    expect(confirmations.single, contains('在「个人文档库」中新建「期末复习」'));
    expect(sent.single.target, pan.root.handle);
    expect(sent.single.name, '期末复习');
    expect(service.outcome, AiFileOutcome.completed);
  });
  testWidgets('已确认的单份扫描件按原编号保存，不扩大为合并组', (tester) async {
    final printer = _Scanner();
    final folder = _Folder();
    final service = _FileProposal(AiFileKind.scanSave)
      ..full = true
      ..criteria = const AiBusinessCriteria(
        reference: (id: '2', parent: '', title: 'Scan202601010000_2_9.pdf'),
      );
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          cloudPrintService: CloudPrintAccess(
            service: printer,
            pickFolder: (current) async => folder,
          ),
        ),
      ),
    );
    expect(printer.ids, ['2', 'fixture']);
    expect(folder.closed, isTrue);
    expect(service.outcome, AiFileOutcome.completed);
  });
  testWidgets('扫描件按原先规则合并，跳过过期文件并等待系统交付', (tester) async {
    final printer = _Scanner();
    final folder = _Folder();
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          cloudPrintService: CloudPrintAccess(
            service: printer,
            pickFolder: (current) async => folder,
          ),
        ),
      ),
    );
    await _tap(tester, '保存扫描件');
    expect(find.text('过期.pdf'), findsNothing);
    await _tap(tester, 'Scan202601010000_9.pdf');
    expect(printer.ids, ['1', '2', 'fixture']);
    expect(folder.closed, isTrue);
    expect(find.textContaining('合并后.pdf'), findsOneWidget);
  });
  testWidgets('全权删除扫描件仍要确认，分别显示成功与失败', (tester) async {
    final printer = _Scanner();
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          cloudPrintService: CloudPrintAccess(service: printer),
        ),
      ),
      service: _Assistant()..full = true,
    );
    await _tap(tester, '删除扫描件');
    expect(find.text('过期.pdf'), findsNothing);
    await _tap(tester, 'Scan202601010000_9.pdf');
    expect(printer.ids, isEmpty);
    await _tap(tester, '删除');
    expect(printer.deleted, isTrue);
    expect(printer.ids, ['1', '2']);
    expect(find.textContaining('1_9.pdf：已删除'), findsOneWidget);
    expect(find.textContaining('2_9.pdf：权限不足'), findsOneWidget);
  });
}

final _samplePng = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);
