import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/app/account/account_scope.dart';
import 'package:ubaa_ui/src/app/app_service/settings.dart';
import 'package:ubaa_ui/src/app/navigation/shell_inputs.dart';
import 'package:ubaa_ui/src/features/agenda/format.dart';
import 'package:ubaa_ui/src/features/assistant/guide_actions.dart';
import 'package:ubaa_ui/src/features/assistant/guide_shell.dart';
import 'package:ubaa_ui/src/features/assistant/guide_platform.dart';
import 'package:ubaa_ui/src/features/coursework/assignment_access.dart';
import 'package:ubaa_ui/src/features/spoc_classroom/player_page.dart';
import '../../agenda/support.dart';
import '../spoc_classroom/fixture.dart';

Future<AiGuideRun> _open(
  WidgetTester tester,
  GuideShell shell, {
  bool readOnly = false,
  ValueChanged<AiPhase>? onPhase,
}) async {
  late BuildContext context;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (c) {
          context = c;
          return const Scaffold();
        },
      ),
    ),
  );
  final generation = ValueNotifier(0);
  addTearDown(generation.dispose);
  return guideInteraction(
    context,
    generation,
    GuideSession(
      shell: () => shell,
      onPhase: onPhase,
      readOnly: readOnly,
      current: () async => shell.current(),
      navigate: (_) => fail('不允许跳转'),
    ),
  );
}

Future<bool> _valid() async => true;

void main() {
  testWidgets('指定课程按本学期真实课程精确匹配，切换学期后不打开旧课程', (tester) async {
    CourseHubCourse course(String name) => CourseHubCourse(
      key: '真实标识$name',
      name: name,
      courseCode: null,
      credit: null,
      teachers: [],
      slots: [],
      nextClass: null,
      spocCourses: [],
      judgeLinks: [],
      assignments: [],
      exams: [],
      grades: [],
    );
    final snapshot = ValueNotifier(
      CourseHubSnapshot(
        termCode: '本学期',
        courses: [course('计算机'), course('计算机实验')],
      ),
    );
    final generation = ValueNotifier(0);
    addTearDown(snapshot.dispose);
    addTearDown(generation.dispose);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final called = <String?>[];
    final shell = GuideShell(
      current: () => true,
      pages: GuidePages(
        context: context,
        hub: ShellCourseHubInputs(courseHub: snapshot),
        openHub: (page, [key]) => called.add(key),
        data: false,
        loans: false,
      ),
    );
    final platform = GuidePlatform(
      context,
      generation,
      shell,
      _valid,
      () => true,
    );
    final link = await platform.course(
      const AiGuidePlan(command: AiGuideCommand.course, course: '计算机'),
    );
    link!.open();
    snapshot.value = CourseHubSnapshot(
      termCode: '下学期',
      courses: [course('计算机')],
    );
    link.open();
    expect(called, ['真实标识计算机']);
  });
  test('按当前身份和校区分流，切换作用域后旧链接失效', () {
    var active = true;
    final opened = <FeatureId>[];
    final shell = GuideShell(
      current: () => active,
      account: const AccountScopeControls(
        scope: AccountScope(
          academic: StudentKind.graduate,
          detectedCampus: CampusArea.hangzhou,
        ),
      ),
      feature: opened.add,
    );
    expect(shell.links.containsKey(AiGuideCommand.boya), isFalse);
    expect(shell.links.containsKey(AiGuideCommand.ygdk), isFalse);
    expect(shell.destination(AiGuideCommand.beijingRooms), isNull);
    final link = shell.destination(AiGuideCommand.hangzhouSpaces)!;
    link.open();
    active = false;
    link.open();
    expect(opened, [FeatureId.hangzhouCgyy]);
  });
  testWidgets('缓存占用隔离，本人明确清理只提交一次，保留空间回收提示', (tester) async {
    final owners = <String>[];
    final shell = GuideShell(
      current: () => true,
      cache: ShellCacheInputs(
        cacheAccountId: '甲',
        onReadCacheUsage: (_) async => const CacheUsageSummary(
          accountId: '乙',
          entryCount: 10,
          contentBytes: 1024,
          databaseBytes: 2048,
          reusableBytes: 1024,
          softLimitBytes: 0,
          hardLimitBytes: 0,
        ),
        onClearBusinessCache: (owner) async {
          owners.add(owner);
          return const CacheClearOutcome(
            compacted: false,
            maintenanceError: CacheMaintenanceFailure.busy,
          );
        },
      ),
    );
    expect(await shell.inspect(AiGuideCommand.cacheUsage), isNull);
    const plan = AiGuidePlan(command: AiGuideCommand.clearCache);
    final read = await _open(tester, shell, readOnly: true);
    expect((await read(plan, _valid))!.unknown, isTrue);
    final ask = await _open(tester, shell);
    await ask(
      AiGuidePlan(
        command: AiGuideCommand.clearCache,
        confirm: (effect) async {
          expect(effect, contains('本机日程和助手历史'));
          return false;
        },
      ),
      _valid,
    );
    expect(owners, isEmpty);
    final run = await _open(tester, shell);
    final confirmed = AiGuidePlan(
      command: AiGuideCommand.clearCache,
      confirm: (_) async => true,
    );
    expect((await run(confirmed, _valid))!.note, contains('稍后释放'));
    expect(await run(confirmed, _valid), isNull);
    expect(owners, ['甲']);
  });
  testWidgets('完整权限也不能代替本人更改统计授权', (tester) async {
    final changed = <bool>[];
    final controls = AppServiceControls(
      view: const AppServiceView(
        available: true,
        telemetryAllowed: true,
        consent: AppServiceConsent.agreed,
        policyVersion: 1,
        agreedPolicyVersion: 1,
        telemetryEnabled: true,
        canErase: false,
        erase: AppServiceEraseStatus.idle,
      ),
      policy: const PrivacyPolicyDocument(
        version: 1,
        title: '测试',
        blocks: [],
        changes: [],
      ),
      onAgree: () async => fail('不可授权'),
      onDecline: () async => fail('不改变政策同意'),
      onTelemetryChanged: (value) async => changed.add(value),
    );
    final run = await _open(
      tester,
      GuideShell(
        current: () => true,
        app: ShellAppInputs(appService: controls),
      ),
    );
    await run(
      AiGuidePlan(
        command: AiGuideCommand.disableTelemetry,
        confirm: (text) async {
          expect(changed, isEmpty);
          expect(text, contains('停止上传'));
          return true;
        },
      ),
      _valid,
    );
    expect(changed, [false]);
  });
  testWidgets('系统取消日历保存时显示取消回执，不报告已导出', (tester) async {
    final service = AgendaService(MemoryAgenda());
    await service.openAccount('合成');
    final phases = <AiPhase>[];
    final plan = AiGuidePlan(
      confirm: (_) async => true,
      command: AiGuideCommand.exportAgenda,
      from: '2026-12-12',
      through: '2026-12-13',
      includeCompleted: false,
    );
    for (final outcome in [
      AgendaFileResult.cancelled,
      AgendaFileResult.superseded,
      AgendaFileResult.savedBeforeScopeChange,
    ]) {
      phases.clear();
      final run = await _open(
        tester,
        GuideShell(
          current: () => true,
          details: ShellDetailInputs(
            agenda: AgendaAccess(
              service: service,
              term: '合成学期',
              saveFile: (_, _, _) async => outcome,
            ),
          ),
        ),
        onPhase: phases.add,
      );
      final card = await run(plan, _valid);
      expect(card!.note, isNot(contains('已导出')));
      if (outcome == AgendaFileResult.cancelled) {
        expect(card.note, contains('已取消'));
        expect(phases, [
          AiPhase.confirmation,
          AiPhase.interaction,
          AiPhase.declined,
        ]);
      } else {
        expect(card.unknown, isTrue);
        expect(phases, [AiPhase.confirmation, AiPhase.interaction]);
      }
      expect(await run(plan, _valid), isNull);
    }
  });
  testWidgets('日历日期与内容明确时不重复选择，保存由本人接力且回执不含路径', (tester) async {
    final backend = MemoryAgenda();
    final service = AgendaService(backend);
    await service.openAccount('合成');
    final names = <String>[];
    final access = AgendaAccess(
      service: service,
      term: '合成学期',
      saveFile: (result, name, valid) async {
        expect(valid(), isTrue);
        names.add(name);
        return AgendaFileResult.saved;
      },
    );
    final run = await _open(
      tester,
      GuideShell(
        current: () => true,
        details: ShellDetailInputs(agenda: access),
      ),
    );
    final plan = AiGuidePlan(
      confirm: (_) async => true,
      command: AiGuideCommand.exportAgenda,
      from: '2026-12-12',
      through: '2026-12-13',
      includeCompleted: false,
    );
    final card = await run(plan, _valid);
    expect(backend.lastQuery!.to, '2026-12-14');
    expect(backend.lastQuery!.includeHidden, isFalse);
    expect(backend.exportedCompleted, isFalse);
    expect(names, ['UBAA-2026-12-12-2026-12-13.ics']);
    expect(card!.note, contains('已导出 1 项'));
    expect(card.note, isNot(contains(names.single)));
  });
  testWidgets('课堂核对两次目录，节次变化不播放；唯一可用目标进入播放器并能返回', (tester) async {
    setViewport(tester);
    final fixture = await ClassroomFixture.load();
    final shell = GuideShell(
      current: () => true,
      details: ShellDetailInputs(
        assignmentAccess: AssignmentDetailAccess(classroom: fixture.access()),
      ),
    );
    final item = fixture.period(ClassroomStatus.replay);
    final plan = AiGuidePlan(
      confirm: (_) async => true,
      command: AiGuideCommand.replay,
      course: fixture.course.name,
      session: item.title,
    );
    fixture.readCatalog = (_) async => fixture.catalogCalls.length == 1
        ? fixture.demoCatalog
        : fixture.withPeriods([]);
    final stale = await _open(tester, shell);
    expect((await stale(plan, _valid))!.unknown, isTrue);
    expect(fixture.sessionCalls, isEmpty);
    fixture.readCatalog = null;
    final run = await _open(tester, shell);
    final pending = run(plan, _valid);
    await tester.pumpAndSettle();
    expect(find.byType(ClassroomPlayerPage), findsOneWidget);
    expect(fixture.sessionCalls, [(fixture.data.courseId, item.subId)]);
    Navigator.pop(tester.element(find.byType(ClassroomPlayerPage)));
    await tester.pumpAndSettle();
    expect((await pending)!.note, contains('已返回助手'));
    expect(fixture.externalUrls, isEmpty);
  });
}
