import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

const _account = 'a1b2c3d4e5f678901234567890abcdef';
const _course = SpocCourse(courseId: 'spoc-c1', name: '编译原理');
const _detail = SpocDetailKey('s-1');
const _title = '词法分析作业';

final class _Picker implements BhpanFilePicker {
  int releases = 0;

  @override
  Future<BhpanLocalFile> pick() async => BhpanLocalFile(
    path: 'fixture',
    name: '词法分析.txt',
    release: () async {
      releases++;
    },
  );
}

FeatureResult _result({required bool submitted, required bool detail}) {
  final due = agendaDay(
    campusDate(DateTime.now()),
  ).add(const Duration(days: 1));
  return FeatureResult.success(
    summary: detail ? 'SPOC 作业详情' : '1 项 SPOC 作业',
    resolvedRoute: ConnectionMode.direct,
    details: [
      FeatureDetail(
        title: _title,
        subtitle: _course.name,
        presentation: SpocAssignmentPresentation(
          courseId: _course.courseId,
          courseName: _course.name,
          assignmentId: _detail.assignmentId,
          dueTime: '${agendaDate(due)} 18:00:00',
          status: submitted
              ? AssignmentSubmissionStatus.submitted
              : AssignmentSubmissionStatus.unsubmitted,
          statusText: submitted ? '已提交' : '未提交',
          isDetail: detail,
        ),
        readNavigation: detail
            ? null
            : FeatureReadNavigation(
                feature: FeatureId.spoc,
                query: FeatureQuery(
                  view: FeatureQueryView.spocDetail,
                  assignmentId: _detail.assignmentId,
                ),
              ),
        actions: [
          if (detail && !submitted)
            SpocSubmitAction(
              assignmentId: _detail.assignmentId,
              courseId: _course.courseId,
              allowedExtensions: const ['txt'],
              maxSubmissions: 1,
            ),
        ],
      ),
    ],
  );
}

final class _SubmitClient extends FakeBridgeSessionClient {
  _SubmitClient() : super(accountId: _account);

  final targets = <(String, String, String, String)>[];

  @override
  Future<ActionResult> spocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  }) {
    targets.add((action.courseId, action.assignmentId, path, name));
    return super.spocSubmitAssignment(action: action, path: path, name: name);
  }
}

void main() {
  for (final (scenario, unknown, lostConnection) in [
    ('成功', false, false),
    ('回执未知', true, false),
    ('回执未知且详情核对断网', true, true),
  ]) {
    testWidgets('学习页提交 SPOC 作业：取消不写，$scenario后只读核对并更新待交状态', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final picker = _Picker();
      final finish = Completer<void>();
      final client = _SubmitClient()
        ..savedSession = true
        ..remoteSpocCourses = [_course]
        ..remoteCoreData[CoreSlotId.spocAssignments] = _result(
          submitted: false,
          detail: false,
        )
        ..remoteDynamicData[_detail] = _result(submitted: false, detail: true);
      client.onWrite = (op) async {
        await finish.future;
        client.remoteCoreData[CoreSlotId.spocAssignments] = _result(
          submitted: true,
          detail: false,
        );
        client.remoteDynamicData[_detail] = _result(
          submitted: true,
          detail: true,
        );
        if (unknown) {
          client.emitEvent(
            const ResourceNeedsRefreshEvent('spoc', mutationSeq: 1),
          );
          throw const BackendException(UbaaErrorCode.outcomeUnknown);
        }
        client.emitEvent(
          const ResourceUpdatedEvent(
            resource: 'spoc',
            mutationSeq: 1,
            batchFinal: true,
          ),
        );
        return ActionResult(operation: op, success: true, message: '提交成功');
      };
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(
            openClientFactory: () => client,
            accountClientFactory: (_, _) => client,
          ),
          bhpanFilePicker: picker,
          localAccountStore: MemoryLocalAccountStore(
            initialAccount: const LocalAccount(id: _account, username: '合成账号'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.byKey(const ValueKey('tab-学习')));
      await tap(find.byKey(const ValueKey('course-hub-quick-assignments')));
      await tap(find.text(_title));
      expect(client.fetchedDynamicSlots, contains(_detail));
      await tap(find.text('提交作业').last);
      expect(find.textContaining('词法分析.txt'), findsOneWidget);
      await tap(find.text('取消'));
      expect(client.writeOperations, isEmpty);
      expect(picker.releases, 1);
      await tap(find.text('提交作业').last);
      final reads = <bool>[];
      client.onFetchDynamicSlot = (key, force, _) async {
        if (key == _detail) {
          reads.add(force);
          if (lostConnection) {
            throw const BackendException(UbaaErrorCode.networkError);
          }
        }
        return client.remoteDynamicData[key];
      };
      await tester.tap(find.text('确认提交'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('正在提交…'), findsOneWidget);
      await tester.tap(find.text('正在提交…'));
      expect(client.writeOperations, [WriteOperation.spocSubmitAssignment]);
      expect(picker.releases, 1);
      finish.complete();
      await tester.pumpAndSettle();
      expect(client.writeOperations, [WriteOperation.spocSubmitAssignment]);
      expect(picker.releases, 2);
      expect(client.targets, [
        (_course.courseId, _detail.assignmentId, 'fixture', '词法分析.txt'),
      ]);
      expect(reads, [true]);
      if (unknown) expect(find.textContaining('结果未确认'), findsWidgets);
      expect(find.text('提交作业'), findsNothing);
      if (!lostConnection) expect(find.text('已提交'), findsWidgets);
      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      final list =
          shell.home.homeStateListenable!.value.sources[FeatureId.spoc]!;
      final assignment =
          list.details.single.presentation as SpocAssignmentPresentation;
      expect(assignment.status, AssignmentSubmissionStatus.submitted);
      await tap(find.byTooltip('返回'));
      expect(find.text('未提交'), findsNothing);
    });
  }
}
