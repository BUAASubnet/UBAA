import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart'
    show AiProfile, AiProfileStore;
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart' show openFeature;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

class _Picker implements BhpanFilePicker {
  int released = 0;
  @override
  Future<BhpanLocalFile> pick() async => BhpanLocalFile(
    path: 'fixture',
    name: '本机.pdf',
    release: () async {
      released++;
    },
  );
}

class _Download implements SpocFilesService {
  final waiting = Completer<SpocRead<SpocDownloadReceipt>>();
  bool started = false;
  final downloads = <String>[];
  @override
  Future<SpocRead<SpocDownloadReceipt>> downloadAssignmentFile(
    SpocSubmittedFile file,
    String destPath,
  ) async {
    downloads.add(file.fileId);
    return (
      route: ConnectionMode.direct,
      data: SpocDownloadReceipt(file.fileName!, 42),
    );
  }

  @override
  Future<SpocRead<List<SpocCourse>>> courses() =>
      const DemoClassroomService().courses();
  @override
  Future<SpocRead<List<SpocCourseFile>>> courseFiles(
    String courseId, {
    String? folderId,
  }) async => (
    route: ConnectionMode.direct,
    data: const [
      SpocCourseFile(
        id: 'file',
        name: '课件.pdf',
        isFolder: false,
        downloadAllowed: true,
      ),
    ],
  );
  @override
  Future<SpocRead<SpocDownloadReceipt>> downloadCourseFile(
    SpocCourseFile file,
    String destPath,
  ) {
    started = true;
    return waiting.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('意外调用 ${invocation.memberName}');
}

class _Saver implements BhpanFileSaver, BhpanDownloadDestination {
  bool delivered = false, discarded = false;
  @override
  String get path => 'fixture';
  @override
  bool get overwrite => false;
  @override
  Future<BhpanDownloadDestination?> select(
    String name,
    bool Function() current,
  ) async => current() ? this : null;
  @override
  Future<void> deliver(bool Function() current) async {
    if (current()) delivered = true;
  }

  @override
  Future<void> discard() async {
    discarded = true;
  }
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await pumpRecoveryUntil(tester, () => target.evaluate().isNotEmpty);
  await tester.ensureVisible(target);
  await pumpRecoveryUntil(
    tester,
    () => target.hitTestable().evaluate().isNotEmpty,
  );
  await tester.tap(target);
}

Future<void> _mount(
  WidgetTester tester,
  FakeBridgeSessionClient client, {
  required BhpanFileSaver saver,
  required _Picker picker,
  required String group,
}) async {
  final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
  await materials.probe();
  final accounts = SecureLocalAccountStore(materials);
  await accounts.retain('fixture-user', retainSession: true);
  final id = (await accounts.read())!.account!.id;
  await AiProfileStore(materials, id).save(
    const AiProfile(
      id: '',
      name: '测试',
      baseUrl: 'https://example.invalid',
      model: 'demo',
      apiKey: 'fixture',
    ),
  );
  await tester.pumpWidget(
    buildTestHost(
      backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: accounts,
      bhpanFilePicker: picker,
      bhpanFileSaver: saver,
    ),
  );
  await _tap(tester, find.byTooltip('打开 UBAA 助手'));
  await _tap(tester, find.text('临时对话'));
  await pumpRecoveryUntil(
    tester,
    () => find.text('退出临时对话').evaluate().isNotEmpty,
  );
  await _tap(tester, find.byTooltip('更多操作'));
  await _tap(tester, find.text('文件办理'));
  await _tap(tester, find.text(group));
}

FeatureResult _task({required bool detail}) => FeatureResult.success(
  resolvedRoute: ConnectionMode.direct,
  details: [
    FeatureDetail(
      title: '合成作业',
      readNavigation: detail
          ? null
          : const FeatureReadNavigation(
              feature: FeatureId.spoc,
              query: FeatureQuery(
                view: FeatureQueryView.spocDetail,
                assignmentId: 'assignment',
              ),
            ),
      presentation: SpocAssignmentPresentation(
        courseId: 'course',
        courseName: '合成课程',
        assignmentId: 'assignment',
        status: AssignmentSubmissionStatus.unsubmitted,
        statusText: '未提交',
        isDetail: detail,
        attachment: detail
            ? const SpocAttachment(fileId: '任务', fileName: '题目.pdf')
            : null,
        submittedFile: detail
            ? const SpocSubmittedFile(fileId: '答案', fileName: '答卷.pdf')
            : null,
      ),
      actions: [
        if (detail)
          const SpocSubmitAction(
            assignmentId: 'assignment',
            courseId: 'course',
            allowedExtensions: ['pdf'],
          ),
      ],
    ),
  ],
);

void main() {
  for (final (label, file, id) in [
    ('下载作业附件', '题目.pdf', '任务'),
    ('下载我的作业提交文件', '答卷.pdf', '答案'),
  ]) {
    testWidgets('真实宿主接线 $label 只下载选中的文件，交付后释放', (tester) async {
      await tester.runAsync(() async {
        final download = _Download();
        final saver = _Saver();
        final client = FakeBridgeSessionClient(spocFiles: download)
          ..savedSession = true;
        client.remoteCoreData[CoreSlotId.spocAssignments] = _task(
          detail: false,
        );
        client.remoteDynamicData[const SpocDetailKey('assignment')] = _task(
          detail: true,
        );
        await _mount(
          tester,
          client,
          saver: saver,
          picker: _Picker(),
          group: '作业',
        );
        await _tap(tester, find.text(label));
        await _tap(tester, find.textContaining(file));
        await _tap(tester, find.text('下载'));
        await pumpRecoveryUntil(
          tester,
          () =>
              saver.delivered &&
              saver.discarded &&
              find.text('作业文件已保存。').evaluate().isNotEmpty,
        );
        expect(download.downloads, [id]);
        expect(client.writeOperations, isEmpty);
      });
    });
  }
  testWidgets('从正式助手临时模式选作业，确认后重新读取并接收宿主回执', (tester) async {
    await tester.runAsync(() async {
      final client = FakeBridgeSessionClient()..savedSession = true;
      client.remoteCoreData[CoreSlotId.spocAssignments] = _task(detail: false);
      const detail = SpocDetailKey('assignment');
      client.remoteDynamicData[detail] = _task(detail: true);
      client.onWrite = (op) async => ActionResult(
        operation: op,
        success: true,
        message: '',
        spocReceipt: const SpocSubmitReceipt(
          fileId: 'file',
          fileName: '最终文件.pdf',
        ),
      );
      final picker = _Picker();
      await _mount(
        tester,
        client,
        saver: _Saver(),
        picker: picker,
        group: '作业',
      );
      await _tap(tester, find.text('提交 SPOC 文件作业'));
      await _tap(tester, find.text('合成作业'));
      await _tap(tester, find.text('确认提交'));
      await pumpRecoveryUntil(
        tester,
        () => find.textContaining('最终文件.pdf').evaluate().isNotEmpty,
      );
      expect(client.writeOperations, [WriteOperation.spocSubmitAssignment]);
      expect(
        client.fetchedDynamicSlots.where((key) => key == detail),
        hasLength(2),
      );
      expect(picker.released, 1);
    });
  });
  for (final stage in ['提交前', '提交后', '结果未知']) {
    testWidgets('作业$stage关闭助手，关闭确认页、释放文件、不重放且可在原业务核对', (tester) async {
      await tester.runAsync(() async {
        final client = FakeBridgeSessionClient()..savedSession = true;
        client.remoteCoreData[CoreSlotId.spocAssignments] = _task(
          detail: false,
        );
        const detail = SpocDetailKey('assignment');
        client.remoteDynamicData[detail] = _task(detail: true);
        client.remoteSpocCourses = [
          const SpocCourse(courseId: 'course', name: '合成课程'),
        ];
        final pending = Completer<ActionResult>();
        client.onWrite = (_) => pending.future;
        final picker = _Picker();
        await _mount(
          tester,
          client,
          saver: _Saver(),
          picker: picker,
          group: '作业',
        );
        final controls = tester.widget<AssistantControls>(
          find.byType(AssistantControls, skipOffstage: false),
        );
        final shell = find.byType(UbaaMainShell, skipOffstage: false);
        final access = tester
            .widget<UbaaMainShell>(shell)
            .details
            .assignmentAccess;
        await _tap(tester, find.text('提交 SPOC 文件作业'));
        await _tap(tester, find.text('合成作业'));
        await pumpRecoveryUntil(
          tester,
          () => find.text('确认提交').evaluate().isNotEmpty,
        );
        final sent = stage != '提交前';
        if (sent) {
          await tester.tap(find.text('确认提交'));
          await pumpRecoveryUntil(
            tester,
            () => client.writeOperations.isNotEmpty,
            settle: false,
          );
        }
        await controls.setEnabled(false);
        await tester.pumpAndSettle();
        expect(find.byType(AssistantEntry, skipOffstage: false), findsNothing);
        expect(find.text('确认提交', skipOffstage: false), findsNothing);
        expect(find.text('提交 SPOC 文件作业', skipOffstage: false), findsNothing);
        expect(find.text('退出临时对话', skipOffstage: false), findsNothing);
        if (stage == '结果未知') {
          pending.completeError(
            const BackendException(UbaaErrorCode.outcomeUnknown),
          );
        } else if (sent) {
          pending.complete(
            ActionResult(
              operation: WriteOperation.spocSubmitAssignment,
              success: true,
              message: '',
              spocReceipt: const SpocSubmitReceipt(
                fileId: 'file',
                fileName: '最终文件.pdf',
              ),
            ),
          );
        }
        await pumpRecoveryUntil(tester, () => picker.released == 1);
        expect(client.writeOperations, [
          if (sent) WriteOperation.spocSubmitAssignment,
        ]);
        expect(client.disposeCalls, 0);
        expect(
          tester.widget<UbaaMainShell>(shell).details.assignmentAccess,
          same(access),
        );
        expect(access.files, isNotNull);
        expect(access.submit, isNotNull);
        expect(find.byTooltip('打开 UBAA 助手'), findsNothing);
        if (stage == '结果未知') {
          final reads = client.fetchedDynamicSlots.where(
            (key) => key == detail,
          );
          expect(reads, hasLength(2));
          await openFeature(tester, FeatureId.spoc);
          await _tap(tester, find.text('合成作业'));
          await pumpRecoveryUntil(tester, () => reads.length > 2);
          expect(client.writeOperations, [WriteOperation.spocSubmitAssignment]);
        }
      });
    });
  }
  for (final logout in [false, true]) {
    testWidgets('下载期间${logout ? '登出' : '返回助手'}，课件不得再交给系统，释放暂存授权', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final download = _Download();
        final saver = _Saver();
        final client = FakeBridgeSessionClient(spocFiles: download)
          ..savedSession = true;
        await _mount(
          tester,
          client,
          saver: saver,
          picker: _Picker(),
          group: '课程与课堂',
        );
        await _tap(tester, find.text('下载课件'));
        await _tap(tester, find.text('课堂直录播演示'));
        await _tap(tester, find.text('课件.pdf'));
        await pumpRecoveryUntil(tester, () => download.started, settle: false);
        if (logout) {
          client.emitEvent(const AccountInvalidatedEvent(reason: '已退出账号'));
          await pumpRecoveryUntil(
            tester,
            () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
          );
        } else {
          await tester.pump(const Duration(milliseconds: 500));
          await tester.binding.handlePopRoute();
          await pumpRecoveryUntil(
            tester,
            () => find.text('退出临时对话').evaluate().isNotEmpty,
          );
        }
        download.waiting.complete((
          route: ConnectionMode.direct,
          data: const SpocDownloadReceipt('课件.pdf', 42),
        ));
        await pumpRecoveryUntil(
          tester,
          () => saver.delivered || saver.discarded,
        );
        expect(saver.delivered, isFalse);
        expect(saver.discarded, isTrue);
      });
    });
  }
}
