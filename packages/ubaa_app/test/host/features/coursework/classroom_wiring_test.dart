import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/host_harness.dart';

const _selected = [
  SpocCourseFile(
    id: 'folder',
    name: '练习',
    isFolder: true,
    downloadAllowed: true,
    batchDownloadAllowed: true,
  ),
  SpocCourseFile(
    id: 'file',
    name: '讲义.pdf',
    isFolder: false,
    downloadAllowed: true,
    batchDownloadAllowed: true,
  ),
];

Future<UbaaMainShell> _mount(
  WidgetTester tester,
  _ClassroomAndFilesService service,
  _Saver saver,
) async {
  final client = FakeBridgeSessionClient(
    accountId: 'fixture',
    classroom: service,
    spocFiles: service,
  );
  await tester.pumpWidget(
    buildTestHost(
      bhpanFileSaver: saver,
      backend: FakeBridgeAdapter(
        openClientFactory: () => client,
        accountClientFactory: (_, _) => client,
      ),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'fixture', username: 'fixture'),
      ),
      preferenceValues: acceptedPrivacyPreferences(),
      credentialVault: MemoryCredentialVault(),
    ),
  );
  await tester.pumpAndSettle();

  return tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
}

void main() {
  testWidgets('宿主使用 SPOC 课程列表的精确标识打开课堂目录', (tester) async {
    final service = _ClassroomAndFilesService();
    final shell = await _mount(tester, service, _Saver());
    final access = shell.host.classroomAccess!;
    expect(access.exportNotes, isNotNull);
    expect(access.exportSlides, isNotNull);
    expect(service.selectedCourseId, isNull);
    final courses = (await access.courses()).data;
    expect(courses.map((course) => course.courseId), [
      'fixture-001',
      'fixture-002',
    ], reason: 'classroom.courses');
    expect(courses.first.name, courses.last.name);
    final catalog = await access.service.catalog(courses.last.courseId);
    expect(service.selectedCourseId, 'fixture-002');
    expect(catalog.data.courseId, '102');
  });

  testWidgets('课堂 PPT 与笔记导出失败经宿主诊断记账并返回带 issueId 的 UiError', (tester) async {
    final service = _ClassroomAndFilesService();
    final client = FakeBridgeSessionClient(
      accountId: 'fixture',
      classroom: service,
      spocFiles: service,
    );
    final diagnostics = LocalDiagnostics();
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'fixture',
            username: 'fixture',
          ),
        ),
        preferenceValues: acceptedPrivacyPreferences(),
        credentialVault: MemoryCredentialVault(),
        startupDiagnostics: diagnostics,
      ),
    );
    await tester.pumpAndSettle();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final access = shell.host.classroomAccess!;

    UiError? slideError;
    try {
      await access.exportSlides!(const []);
    } on UiError catch (error) {
      slideError = error;
    }
    expect(slideError, isNotNull);
    expect(slideError!.issueId, isNotNull);
    expect(
      diagnostics.records.any(
        (record) =>
            record.issueId == slideError!.issueId &&
            record.operation == DiagnosticOperation.classroomSlides,
      ),
      isTrue,
    );

    UiError? notesError;
    try {
      await access.exportNotes!(
        metadata: const ClassroomNotesMetadata(
          courseTitle: '测试课',
          sessionTitle: '第1讲',
          startSecs: 0,
          endSecs: 60,
        ),
        options: const ClassroomNotesExportOptions(
          format: ClassroomNotesFormat.markdown,
          includeSummary: true,
          includeChapters: false,
          includeTranscript: false,
          includeTimestamps: false,
        ),
        isCurrent: () => true,
      );
    } on UiError catch (error) {
      notesError = error;
    }
    expect(notesError, isNotNull);
    expect(notesError!.issueId, isNotNull);
    expect(
      diagnostics.records.any(
        (record) =>
            record.issueId == notesError!.issueId &&
            record.operation == DiagnosticOperation.classroomSummary,
      ),
      isTrue,
    );
  });

  testWidgets('课件多选经宿主只请求和交付一次 ZIP，离开后只清理暂存', (tester) async {
    final service = _ClassroomAndFilesService();
    final saver = _Saver();
    final shell = await _mount(tester, service, saver);
    final download = shell.host.spocFiles!.downloadCourseZip!;
    final receipt = await download(_selected, () => true, (_) {});
    expect(receipt?.byteLen, 42);
    expect(service.zipRequests.single, ['folder', 'file']);
    expect(saver.names, ['课程文件.zip']);
    expect(saver.destinations.single.delivered, isTrue);
    expect(saver.destinations.single.discarded, isTrue);

    var current = true;
    service.onDownload = () => current = false;
    expect(await download(_selected, () => current, (_) {}), isNull);
    expect(saver.destinations.last.delivered, isFalse);
    expect(saver.destinations.last.discarded, isTrue);
  });

  test('批量下载拒绝空选择与受限项，不弹保存面板', () async {
    final service = _ClassroomAndFilesService();
    final saver = _Saver();
    final delivery = SpocFilesDelivery(service: service, saver: saver);
    for (final items in const <List<SpocCourseFile>>[
      [],
      [
        ..._selected,
        SpocCourseFile(
          id: 'restricted',
          name: '只允许单项',
          isFolder: false,
          downloadAllowed: true,
          batchDownloadAllowed: false,
        ),
      ],
    ]) {
      await expectLater(
        delivery.downloadCourseZip(items, () => true, (_) {}),
        throwsA(isA<UiError>()),
      );
    }
    expect(saver.destinations, isEmpty);
    expect(service.zipRequests, isEmpty);
  });

  test('作业附件和课件下载清理暂存后仍向调用方抛出异常', () async {
    final service = _ClassroomAndFilesService();
    final saver = _Saver();
    final delivery = SpocFilesDelivery(service: service, saver: saver);
    final expected = isA<BackendException>()
        .having((error) => error.code, 'code', UbaaErrorCode.timeout)
        .having((error) => error.kind, 'kind', UbaaErrorKind.network);
    await expectLater(
      delivery.downloadAssignment(
        const SpocSubmittedFile(fileId: 'fixture'),
        () => true,
      ),
      throwsA(expected),
    );
    await expectLater(
      delivery.downloadCourse(
        const SpocCourseFile(
          id: 'fixture',
          name: '讲义',
          isFolder: false,
          downloadAllowed: true,
          batchDownloadAllowed: true,
        ),
        () => true,
      ),
      throwsA(expected),
    );
    service.onDownload = () => throw _ClassroomAndFilesService._downloadFailure;
    await expectLater(
      delivery.downloadCourseZip(_selected, () => true, (_) {}),
      throwsA(expected),
    );
    expect(saver.destinations, hasLength(3));
    for (final destination in saver.destinations) {
      expect(destination.discarded, isTrue);
      expect(destination.delivered, isFalse);
    }
  });
}

class _Saver implements BhpanFileSaver {
  final destinations = <_Destination>[];
  final names = <String>[];

  @override
  Future<BhpanDownloadDestination> select(
    String name,
    bool Function() isCurrent,
  ) async {
    names.add(name);
    final destination = _Destination();
    destinations.add(destination);
    return destination;
  }
}

class _Destination implements BhpanDownloadDestination {
  var discarded = false, delivered = false;

  @override
  String get path => 'fixture.pdf';
  @override
  bool get overwrite => false;
  @override
  Future<void> deliver(bool Function() isCurrent) async => delivered = true;
  @override
  Future<void> discard() async => discarded = true;
}

class _ClassroomAndFilesService implements ClassroomService, SpocFilesService {
  static const _base = DemoClassroomService();
  String? selectedCourseId;
  final zipRequests = <List<String>>[];
  void Function()? onDownload;

  @override
  Future<ReadResult<List<SpocCourse>>> courses() async => ReadResult(
    resolvedRoute: ConnectionMode.direct,
    data: const [
      SpocCourse(courseId: 'fixture-001', name: '同名课堂'),
      SpocCourse(courseId: 'fixture-002', name: '同名课堂'),
    ],
  );

  @override
  Future<ReadResult<ClassroomCatalog>> catalog(String kcid) async {
    selectedCourseId = kcid;
    return ReadResult(
      resolvedRoute: ConnectionMode.direct,
      data: const ClassroomCatalog(
        courseId: '102',
        title: '同名课堂',
        teachers: [],
        termName: '合成学期',
        sessions: [],
      ),
    );
  }

  static const _downloadFailure = BackendException(
    UbaaErrorCode.timeout,
    kind: UbaaErrorKind.network,
  );

  @override
  Future<ReadResult<SpocDownloadReceipt>> downloadAssignmentFile(
    SpocSubmittedFile file,
    String destPath,
  ) async => throw _downloadFailure;

  @override
  Future<ReadResult<SpocDownloadReceipt>> downloadCourseFile(
    SpocCourseFile file,
    String destPath,
  ) async => throw _downloadFailure;

  @override
  Future<ReadResult<SpocDownloadReceipt>> downloadCourseZip(
    List<String> ids,
    String destPath,
    SpocZipTransfer onTransfer,
  ) async {
    zipRequests.add(ids);
    onDownload?.call();
    return ReadResult(
      resolvedRoute: ConnectionMode.direct,
      data: const SpocDownloadReceipt(fileName: '课程文件.zip', byteLen: 42),
    );
  }

  @override
  Future<ReadResult<ClassroomSession>> session(String courseId, String subId) =>
      _base.session(courseId, subId);

  @override
  Future<ReadResult<ClassroomTranscript>> transcript(
    String subId,
    String resourceGuid,
  ) => _base.transcript(subId, resourceGuid);

  @override
  Future<ReadResult<ClassroomSummary>> summary(
    String subId,
    String resourceGuid,
  ) => _base.summary(subId, resourceGuid);

  @override
  Future<ReadResult<ClassroomSlides>> slides(
    String courseId,
    String subId,
    String resourceGuid,
  ) => _base.slides(courseId, subId, resourceGuid);

  @override
  Future<ReadResult<List<SpocCourseFile>>> courseFiles(
    String courseId, {
    String? folderId,
  }) => _base.courseFiles(courseId, folderId: folderId);
}
