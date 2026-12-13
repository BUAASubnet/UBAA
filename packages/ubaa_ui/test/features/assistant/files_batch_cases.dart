part of 'files_test.dart';

class _BatchDrive extends pan.Files {
  _BatchDrive() {
    contents = [
      pan.folder,
      for (final title in ['甲', '乙', '丙', '甲备份'])
        BhpanItem(
          handle: '句柄$title',
          name: title,
          kind: BhpanItemKind.file,
          scope: BhpanScope.personal,
        ),
    ];
  }
  final downloaded = <String>[];
  @override
  Future<BhpanDownloadReceipt> download(
    List<String> handles,
    String name,
    String path,
    bool overwrite,
    BhpanTransferTask transfer,
  ) async {
    downloaded.addAll(handles);
    return const BhpanDownloadReceipt(bytes: 99, batch: true);
  }
}

FeatureResult _downloads(String? id, {bool changed = false}) =>
    FeatureResult.success(
      resolvedRoute: ConnectionMode.direct,
      details: [
        for (final name in id == null ? ['甲', '乙'] : [id])
          FeatureDetail(
            title: '实验$name',
            presentation: SpocAssignmentPresentation(
              courseId: '课程号',
              courseName: '物理',
              assignmentId: name,
              status: AssignmentSubmissionStatus.submitted,
              statusText: '已交',
              isDetail: id != null,
              attachment: SpocAttachment(
                fileId: '附件$name${changed ? '变' : ''}',
                fileName: '题目$name',
              ),
              submittedFile: SpocSubmittedFile(
                fileId: '本人$name',
                fileName: '答卷$name',
              ),
            ),
          ),
      ],
    );
void _batchTests() {
  testWidgets('凭上轮文件和父目录句柄直接交接根目录文件，不要求重选位置', (tester) async {
    final drive = _BatchDrive(), recycled = <String>[];
    final service = _FileProposal(AiFileKind.bhpanRecycle)
      ..full = true
      ..criteria = const AiBusinessCriteria(
        reference: (parent: 'root', id: '句柄乙', title: '乙'),
      );
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(bhpanService: drive),
        write: (m) async {
          recycled.add(m.target);
          return const ActionResult(
            operation: WriteOperation.bhpan,
            success: true,
            message: '',
            bhpanReceipt: BhpanReceipt(),
          );
        },
      ),
      prompt: '把上一项移到回收站',
    );
    expect(recycled, isEmpty);
    await _tap(tester, '移入回收站');
    expect(recycled, ['句柄乙']);
  });
  testWidgets('目录范围未知时即使有排除条件也不能下载全部', (tester) async {
    final drive = _BatchDrive(), dest = _Destination();
    final service = _FileProposal(AiFileKind.bhpanDownload)
      ..full = true
      ..criteria = const AiBusinessCriteria(
        folder: '根目录',
        fields: [AiBusinessField.batchAll],
        terms: ['*'],
        exclude: ['备份'],
      );
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          bhpanService: drive,
          onPickBhpanDownload: (_, _) async {
            drive.contents.add(
              const BhpanItem(
                handle: '新增',
                name: '新增文件',
                kind: BhpanItemKind.file,
                scope: BhpanScope.personal,
              ),
            );
            return dest;
          },
        ),
      ),
      prompt: '下载根目录下除备份外的全部文件',
    );
    expect(drive.downloaded, isEmpty);
    expect(find.textContaining('目录不完整'), findsWidgets);
  });
  testWidgets('源和目标文件夹内容变动不等于换了目录，第二笔仍用原始句柄且不重复写入', (tester) async {
    final drive = _BatchDrive(), seen = <String?>[];
    final service = _FileProposal(AiFileKind.bhpanMove)
      ..full = true
      ..criteria = const AiBusinessCriteria(
        folder: '根目录',
        destination: '课程资料',
        fields: [AiBusinessField.batchName, AiBusinessField.batchName],
        terms: ['乙', '甲'],
      );
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(bhpanService: drive),
        write: (request) async {
          seen.add(request.target);
          drive.contents.removeWhere((item) => item.handle == request.target);
          drive.contents[0] = BhpanItem(
            handle: pan.folder.handle,
            name: pan.folder.name,
            kind: BhpanItemKind.folder,
            scope: BhpanScope.personal,
            modifiedAt: DateTime(2026, 12, 18),
          );
          return const ActionResult(
            operation: WriteOperation.bhpan,
            success: true,
            message: '',
            bhpanReceipt: BhpanReceipt(),
          );
        },
      ),
    );
    expect(seen, isEmpty);
    await _tap(tester, '移动');
    expect(seen, ['句柄乙', '句柄甲']);
  });
  testWidgets('批量下载作业附件逐件交付，用户取消后停止，不重复扫描全部详情', (tester) async {
    final service = _FileProposal(AiFileKind.spocAttachmentDownload)
      ..full = true
      ..criteria = const AiBusinessCriteria(
        fields: [AiBusinessField.batchName, AiBusinessField.batchName],
        terms: ['题目乙', '题目甲'],
      );
    final read = <String?>[];
    final files = <String>[];
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        readAssignments: (id) async {
          read.add(id);
          return _downloads(id);
        },
        assignments: AssignmentDetailAccess(
          files: SpocFilesAccess(
            downloadFile: (file, current) async {
              files.add(file.fileId);
              return null;
            },
          ),
        ),
      ),
    );
    expect(files, isEmpty);
    await _tap(tester, '下载');
    expect(files, ['附件乙']);
    expect(read, [null, '甲', '乙', '乙']);
    expect(find.textContaining('尚未执行'), findsWidgets);

    expect(service.outcome, AiFileOutcome.cancelled);
  });
  for (final reason in ['按标题', '缺页', '缺项', '排除作业']) {
    testWidgets('批量附件按真实作业限定目标：$reason', (tester) async {
      final byTitle = reason == '按标题';
      final service = _FileProposal(AiFileKind.spocAttachmentDownload)
        ..full = true
        ..criteria = byTitle
            ? const AiBusinessCriteria(
                fields: [AiBusinessField.batchName, AiBusinessField.batchName],
                terms: ['实验乙', '实验甲'],
              )
            : AiBusinessCriteria(
                fields: const [AiBusinessField.batchAll],
                terms: const ['*'],
                exclude: reason == '排除作业' ? ['实验甲'] : [],
              );
      final seen = <String>[];
      await _propose(
        tester,
        service,
        AiFileAccess(
          isCurrent: () => true,
          readAssignments: (id) async {
            if (id != null) return _downloads(id);
            return FeatureResult.success(
              resolvedRoute: ConnectionMode.direct,
              pagination: reason == '缺页'
                  ? const FeaturePagination(
                      page: 2,
                      size: 2,
                      total: 2,
                      hasMore: false,
                    )
                  : null,
              details: [
                ..._downloads(null).details,
                if (reason == '缺项') const FeatureDetail(title: '实验丙'),
              ],
            );
          },
          assignments: AssignmentDetailAccess(
            files: SpocFilesAccess(
              downloadFile: (file, _) async {
                seen.add(file.fileId);
                return SpocDownloadReceipt(file.fileName!, 1);
              },
            ),
          ),
        ),
      );
      expect(seen, isEmpty);
      if (byTitle || reason == '排除作业') {
        await _tap(tester, '下载');
        expect(seen, ['附件乙', if (byTitle) '附件甲']);

        expect(service.outcome, AiFileOutcome.completed);
      } else {
        expect(service.outcome, AiFileOutcome.skipped);
      }
    });
  }
  for (final reason in ['换文件', '引用错课', '正常引用', '唯一子串']) {
    testWidgets('附件核对作业、课程、名称和文件身份：$reason', (tester) async {
      final service = _FileProposal(AiFileKind.spocAttachmentDownload)
        ..full = true
        ..criteria = AiBusinessCriteria(
          reference: (
            parent: reason == '引用错课' ? '错课' : '课程号',
            id: '乙',
            title: '实验乙',
          ),
          terms: [reason == '唯一子串' ? '题目' : '题目乙'],
        );
      final seen = <String>[];
      var n = 0;
      await _propose(
        tester,
        service,
        AiFileAccess(
          isCurrent: () => true,
          readAssignments: (id) async =>
              _downloads(id, changed: reason == '换文件' && id != null && ++n > 1),
          assignments: AssignmentDetailAccess(
            files: SpocFilesAccess(
              downloadFile: (file, current) async {
                seen.add(file.fileId);
                return SpocDownloadReceipt(file.fileName!, 1);
              },
            ),
          ),
        ),
        prompt: '下载刚才那份作业的附件',
      );
      expect(seen, isEmpty);
      if (reason == '换文件' || reason == '正常引用') await _tap(tester, '下载');
      expect(seen, reason == '正常引用' ? ['附件乙'] : isEmpty);
    });
  }
  testWidgets('云盘移动整批确认，取消后不发送任何目标', (tester) async {
    final drive = _BatchDrive();
    final sent = <String?>[];
    final service = _FileProposal(AiFileKind.bhpanMove)
      ..criteria = const AiBusinessCriteria(
        folder: '根目录',
        destination: '课程资料',
        fields: [
          AiBusinessField.batchName,
          AiBusinessField.batchName,
          AiBusinessField.batchName,
        ],
        terms: ['乙', '甲', '丙'],
      );
    await _propose(
      tester,
      service,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(bhpanService: drive),
        write: (request) async {
          sent.add(request.target);
          return const ActionResult(
            operation: WriteOperation.bhpan,
            success: true,
            message: '',
            bhpanReceipt: BhpanReceipt(),
          );
        },
      ),
    );
    expect(sent, isEmpty);
    expect(find.text('确认移动 3 项？'), findsOneWidget);
    expect(find.textContaining('乙\n甲\n丙'), findsOneWidget);
    await _tap(tester, '取消');
    expect(sent, isEmpty);
    expect(service.outcome, AiFileOutcome.cancelled);
  });
  for (final type in ['spocAttachmentDownload', 'spocSubmissionDownload']) {
    testWidgets('从真实作业详情交付 $type 而非同名的另一类文件', (tester) async {
      final kind = AiFileKind.values.byName(type);
      final service = _FileProposal(kind)
        ..full = true
        ..criteria = AiBusinessCriteria(
          fields: [
            AiBusinessField.values.byName('assignment'),
            AiBusinessField.course,
          ],
          terms: ['实验乙', '物理'],
        );
      final seen = <String>[];
      await _propose(
        tester,
        service,
        AiFileAccess(
          isCurrent: () => true,
          readAssignments: (id) async => _downloads(id),
          assignments: AssignmentDetailAccess(
            files: SpocFilesAccess(
              downloadFile: (file, current) async {
                expect(current(), isTrue);
                seen.add(file.fileId);
                return SpocDownloadReceipt(file.fileName!, 1);
              },
            ),
          ),
        ),
        prompt: '下载物理实验乙的${kind.label}',
      );
      expect(seen, isEmpty);
      await _tap(tester, '下载');
      expect(seen, [type == 'spocAttachmentDownload' ? '附件乙' : '本人乙']);
      expect(find.textContaining('答卷乙'), findsNothing);
    });
  }
  for (final kind in [
    AiFileKind.bhpanMove,
    AiFileKind.bhpanCopy,
    AiFileKind.bhpanDownload,
  ]) {
    testWidgets('云盘多选 $kind 精确匹配，打包下载，写入未知即停', (tester) async {
      final drive = _BatchDrive(), dest = _Destination();
      final sent = <String?>[];
      final service = _FileProposal(kind)
        ..full = true
        ..criteria = AiBusinessCriteria(
          folder: '根目录',
          destination: kind == AiFileKind.bhpanDownload ? null : '课程资料',
          fields: List.filled(3, AiBusinessField.values.byName('batchName')),
          terms: ['乙', '甲', '丙'],
        );
      await _propose(
        tester,
        service,
        AiFileAccess(
          isCurrent: () => true,
          files: ShellFileInputs(
            bhpanService: drive,
            onPickBhpanDownload: (suggested, current) async {
              expect(suggested, endsWith('.zip'));
              return dest;
            },
          ),
          write: (request) async {
            sent.add(request.target);
            expect(request.destination, 'folder');
            if (sent.length == 2)
              return const ActionResult(
                operation: WriteOperation.bhpan,
                success: false,
                message: '',
                issue: UiError(
                  code: UbaaErrorCode.timeout,
                  title: '超时',
                  message: '待核实',
                ),
              );
            return const ActionResult(
              operation: WriteOperation.bhpan,
              success: true,
              message: '',
              bhpanReceipt: BhpanReceipt(),
            );
          },
        ),
        prompt: '${kind.label}根目录下乙、甲、丙',
      );
      expect(sent, isEmpty);
      expect(drive.downloaded, isEmpty);
      await _tap(tester, kind.label.substring(0, 2));
      if (kind == AiFileKind.bhpanDownload) {
        expect(drive.downloaded, ['句柄乙', '句柄甲', '句柄丙']);
        expect(dest.delivered && dest.discarded, isTrue);
        expect(sent, isEmpty);
      } else {
        expect(sent, ['句柄乙', '句柄甲']);
        for (final status in ['已完成', '结果未确认', '尚未执行']) {
          expect(find.textContaining(status), findsWidgets);
        }
      }
    });
  }
}
