import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/src/features/coursework/assignment_view.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('回放问答只借用当前账号的助手，退出后旧引用失效', (tester) async {
    await tester.runAsync(() async {
      final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      await accounts.retain('fixture-user', retainSession: true);
      final service = _ClassroomAndFilesService();
      final client = FakeBridgeSessionClient(
        classroom: service,
        spocFiles: service,
      )..savedSession = true;
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
          localAccountStore: accounts,
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );
      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      final access = shell.details.assignmentAccess.classroom!;
      final localOcr = access.localOcr;
      expect(access.study, isNull);
      final controls = tester.widget<AssistantControls>(
        find.byType(AssistantControls),
      );
      await controls.setEnabled(true);
      await tester.pumpAndSettle();
      final initial = access.study!;
      await controls.setEnabled(false);
      await tester.pumpAndSettle();
      expect(access.study, isNull);
      expect(access.localOcr, same(localOcr));
      expect(
        tester
            .widget<UbaaMainShell>(find.byType(UbaaMainShell))
            .details
            .assignmentAccess,
        same(shell.details.assignmentAccess),
      );
      await expectLater(initial.profiles(), throwsA(isA<AiException>()));
      await controls.setEnabled(true);
      await tester.pumpAndSettle();
      final study = access.study!;
      expect(study, isNot(same(initial)));
      expect(await study.profiles(), isEmpty);
      final revoked = study.recordingInvalidated.first;
      client.emitEvent(const AccountInvalidatedEvent(reason: '已退出账号'));
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      await revoked;
      await expectLater(study.profiles(), throwsA(isA<AiException>()));
    });
  });

  testWidgets('宿主使用 SPOC 课程列表的精确标识打开课堂目录', (tester) async {
    final service = _ClassroomAndFilesService();
    final client = FakeBridgeSessionClient(
      accountId: 'fixture',
      classroom: service,
      spocFiles: service,
    );
    Uri? opened;
    final playback = MemoryVideoPlaybackCapability();
    final saver = _Saver();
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
        videoPlayback: playback,
        bhpanFileSaver: saver,
        urlOpener: (uri) async {
          opened = uri;
          return true;
        },
      ),
    );
    await tester.pumpAndSettle();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final access = shell.details.assignmentAccess.classroom!;
    final files = shell.details.assignmentAccess.files!;
    expect(service.selectedCourseId, isNull);
    expect(
      (await files.service?.courses())?.data.map((course) => course.courseId),
      ['fixture-001', 'fixture-002'],
      reason: 'files.service',
    );
    expect(files.downloadFile, isNotNull, reason: 'files.downloadFile');
    expect(
      files.downloadCourseFile,
      isNotNull,
      reason: 'files.downloadCourseFile',
    );
    expect(access.playback, same(playback));
    expect(access.exportSlides, isNotNull, reason: 'classroom.exportSlides');
    final courses = (await access.courses()).data;
    expect(courses.map((course) => course.courseId), [
      'fixture-001',
      'fixture-002',
    ], reason: 'classroom.courses');
    expect(courses.first.name, courses.last.name);
    final catalog = await access.service.catalog(courses.last.courseId);
    expect(service.selectedCourseId, 'fixture-002');
    expect(catalog.data.courseId, '102');
    final external = Uri.parse('https://example.invalid/video');
    await access.openExternal(external);
    expect(opened, external);
    final timeout = isA<UiError>().having(
      (error) => error.code,
      'code',
      UbaaErrorCode.timeout,
    );
    await expectLater(
      files.downloadFile!(
        const SpocSubmittedFile(fileId: 'fixture'),
        () => true,
      ),
      throwsA(timeout),
    );
    await expectLater(
      files.downloadCourseFile!(
        const SpocCourseFile(
          id: 'fixture',
          name: '讲义',
          isFolder: false,
          downloadAllowed: true,
        ),
        () => true,
      ),
      throwsA(timeout),
    );
    expect(saver.destinations, hasLength(2));
  });

  for (final feature in [FeatureId.spoc, FeatureId.judge]) {
    testWidgets('生产宿主将${feature.title}接到作业专属页', (tester) async {
      final service = _ClassroomAndFilesService();
      final client = FakeBridgeSessionClient(
        accountId: 'fixture',
        classroom: service,
        spocFiles: service,
      );
      final picker = _Picker();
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
          bhpanFilePicker: picker,
          initialDestination: UiDestination.study,
        ),
      );
      await tester.pumpAndSettle();
      await openFeature(tester, feature);
      final page = tester.widget<AssignmentDetailView>(
        find.byType(AssignmentDetailView),
      );
      expect(page.feature, feature);
      if (feature == FeatureId.spoc) {
        final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        expect(page.access, same(shell.details.assignmentAccess));
        expect(page.access.files, isNotNull, reason: 'files');
        expect(page.access.classroom, isNotNull, reason: 'classroom');
        expect(page.access.submit, isNotNull, reason: 'submit');
        expect(page.access.pickFile, isNotNull, reason: 'pickFile');
        final file = await page.access.pickFile!();
        expect(file?.path, picker.file.path);
        expect(file?.name, picker.file.name);
        await file?.release?.call();
        expect(picker.released, 1);
      } else {
        expect(page.onQuery, isNotNull);
        expect(page.access.files, isNull);
        expect(page.access.classroom, isNull);
        expect(page.access.submit, isNull);
        expect(page.access.pickFile, isNull);
      }
    });
  }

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
        ),
        () => true,
      ),
      throwsA(expected),
    );
    expect(saver.destinations, hasLength(2));
    for (final destination in saver.destinations) {
      expect(destination.discarded, isTrue);
      expect(destination.delivered, isFalse);
    }
  });
}

final class _Picker implements BhpanFilePicker {
  int released = 0;

  late final file = BhpanLocalFile(
    path: 'selected_uuid',
    name: '合成作业.pdf',
    release: () async => released++,
  );

  @override
  Future<BhpanLocalFile?> pick() async => file;
}

class _Saver implements BhpanFileSaver {
  final destinations = <_Destination>[];

  @override
  Future<BhpanDownloadDestination> select(
    String name,
    bool Function() isCurrent,
  ) async {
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

  @override
  Future<SpocRead<List<SpocCourse>>> courses() async => (
    route: ConnectionMode.direct,
    data: const [
      SpocCourse(courseId: 'fixture-001', name: '同名课堂'),
      SpocCourse(courseId: 'fixture-002', name: '同名课堂'),
    ],
  );

  @override
  Future<ClassroomRead<ClassroomCatalog>> catalog(String kcid) async {
    selectedCourseId = kcid;
    return (
      route: ConnectionMode.direct,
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
  Future<SpocRead<SpocDownloadReceipt>> downloadAssignmentFile(
    SpocSubmittedFile file,
    String destPath,
  ) async => throw _downloadFailure;

  @override
  Future<SpocRead<SpocDownloadReceipt>> downloadCourseFile(
    SpocCourseFile file,
    String destPath,
  ) async => throw _downloadFailure;

  @override
  Future<ClassroomRead<ClassroomSession>> session(
    String courseId,
    String subId,
  ) => _base.session(courseId, subId);

  @override
  Future<ClassroomRead<ClassroomTranscript>> transcript(
    String subId,
    String resourceGuid,
  ) => _base.transcript(subId, resourceGuid);

  @override
  Future<ClassroomRead<ClassroomSummary>> summary(
    String subId,
    String resourceGuid,
  ) => _base.summary(subId, resourceGuid);

  @override
  Future<ClassroomRead<ClassroomSlides>> slides(
    String courseId,
    String subId,
    String resourceGuid,
  ) => _base.slides(courseId, subId, resourceGuid);

  @override
  Future<SpocRead<List<SpocCourseFile>>> courseFiles(
    String courseId, {
    String? folderId,
  }) => _base.courseFiles(courseId, folderId: folderId);
}
