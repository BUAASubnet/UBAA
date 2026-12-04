import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/course_hub/course_page.dart';
import 'package:ubaa_ui/src/features/coursework/assignment_content.dart'
    show AssignmentCard;
import 'package:ubaa_ui/src/features/coursework/course_files_view.dart';
import 'package:ubaa_ui/src/features/coursework/spoc_files_access.dart';
import 'package:ubaa_ui/src/features/spoc_classroom/classroom_view.dart';

import 'fixture.dart';

class _FilesStub implements SpocFilesService {
  @override
  Future<SpocRead<List<SpocCourse>>> courses() async =>
      (route: ConnectionMode.direct, data: const <SpocCourse>[]);

  @override
  Future<SpocRead<List<SpocCourseFile>>> courseFiles(
    String courseId, {
    String? folderId,
  }) async => (route: ConnectionMode.direct, data: const <SpocCourseFile>[]);

  @override
  Future<SpocRead<SpocDownloadReceipt>> downloadAssignmentFile(
    SpocSubmittedFile file,
    String destPath,
  ) => throw UnimplementedError();

  @override
  Future<SpocRead<SpocDownloadReceipt>> downloadCourseFile(
    SpocCourseFile file,
    String destPath,
  ) => throw UnimplementedError();
}

void main() {
  testWidgets('课件列表在 200 个文件下使用虚拟滚动，仅挂载可见项', (tester) async {
    final files = [
      for (var i = 0; i < 200; i++)
        SpocCourseFile(
          id: 'file-$i',
          name: '课件第 $i 份讲义.pdf',
          isFolder: false,
          downloadAllowed: true,
          extension: 'pdf',
        ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CourseFilesView(
            access: SpocFilesAccess(service: _FilesStub()),
            courseId: 'c1',
            courseName: '合成课程',
            embedded: true,
            initialItems: files,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ListView), findsOneWidget);
    expect(find.text('课件第 0 份讲义.pdf'), findsOneWidget);
    expect(find.text('课件第 199 份讲义.pdf'), findsNothing);
  });

  testWidgets('课堂节次列表在 120 节课下虚拟滚动，且不再为每节不可播放行挂载 Tooltip', (tester) async {
    final fixture = await ClassroomFixture.load();
    final baseSecs = DateTime.utc(2026, 9, 7, 8).millisecondsSinceEpoch ~/ 1000;
    final sessions = [
      for (var i = 0; i < 120; i++)
        ClassroomSessionSummary(
          subId: 'sub-$i',
          title: '第 $i 节 第${i + 1}节',
          week: (i ~/ 4) + 1,
          startSecs: baseSecs + i * 86400,
          endSecs: baseSecs + i * 86400 + 3600,
          room: 'A${100 + i}',
          lecturer: '教师',
          status: i.isEven ? ClassroomStatus.noReplay : ClassroomStatus.replay,
        ),
    ];
    await pumpClassroom(
      tester,
      Scaffold(
        body: ClassroomSessionList(
          access: fixture.access(),
          catalog: ClassroomCatalog(
            courseId: 'c1',
            title: '合成课堂',
            teachers: const [],
            termName: '合成学期',
            sessions: sessions,
          ),
          courseName: '合成课堂',
          onRefresh: () async {},
        ),
      ),
    );

    expect(find.textContaining('A216'), findsOneWidget);
    expect(find.textContaining('A100'), findsNothing);
    expect(find.byType(Tooltip), findsNothing);
  });

  testWidgets('课程作业页在 150 项已提交作业下折叠时不构建卡片，展开后按需虚拟化', (tester) async {
    final doneItems = [
      for (var i = 0; i < 150; i++)
        CourseHubAssignment(
          feature: FeatureId.spoc,
          detail: FeatureDetail(
            title: '历史作业 #$i',
            presentation: SpocAssignmentPresentation(
              courseId: 'spoc-1',
              courseName: '合成课程',
              assignmentId: 'assign-$i',
              status: AssignmentSubmissionStatus.submitted,
              statusText: '已提交',
            ),
          ),
        ),
    ];
    final course = CourseHubCourse(
      key: 'code:A',
      name: '合成课程',
      courseCode: 'A',
      credit: null,
      teachers: const [],
      slots: const [FeatureDetail(title: '排课')],
      nextClass: null,
      spocCourses: const [],
      judgeLinks: const [],
      assignments: doneItems,
      exams: const [],
      grades: const [],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CourseHubCoursePage(
            snapshot: CourseHubSnapshot(
              courses: [course],
              sources: {
                for (final source in CourseHubSource.values)
                  source: const CourseHubSourceStatus(
                    CourseHubSourceState.ready,
                  ),
              },
            ),
            courseKey: course.key,
            onOpenAssignment: (_) {},
            onOpenFeature: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AssignmentCard), findsNothing);
    await tester.tap(find.text('已提交（150）'));
    await tester.pumpAndSettle();
    expect(find.text('历史作业 #0'), findsOneWidget);
    expect(find.text('历史作业 #149'), findsNothing);
  });
}
