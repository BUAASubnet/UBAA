import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../agenda/support.dart';
import '../support/home_shell_harness.dart';

Widget app({
  required UiDestination destination,
  AgendaService? agenda,
  CloudPrintAccess? print,
  ValueChanged<String>? onFeatureOpened,
  bool connecting = false,
  ConnectionMode route = ConnectionMode.direct,
  String term = '2026-1',
  RoutePolicy policy = RoutePolicy.auto,
  String account = 'fixture',
  int agendaEpoch = 0,
}) {
  final shell = UbaaMainShell(
    user: null,
    cacheAccountId: account,
    snapshots: const {},
    routePolicy: policy,
    activeRoutes: [route],
    agendaSchoolRoute: route,
    agenda: AgendaAccess(service: agenda, term: term),
    agendaEpoch: agendaEpoch,
    cloudPrintService: print,
    onFeatureOpened: onFeatureOpened,
    connecting: connecting,
    initialDestination: destination,
    onRefresh: () async {},
    onRetryFeature: (_) async {},
    onLogout: () async {},
    onLogoutAndClearAccount: () async {},
    onRoutePolicyChanged: (_) async {},
  );
  return MaterialApp(
    theme: UbaaTheme.light(),
    home: print == null ? shell : HomeShellHarness(child: shell),
  );
}

void main() {
  testWidgets('自动恢复路线和学期后保留新建日程草稿并可保存', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = MemoryAgenda();
    final service = AgendaService(backend);
    await service.openAccount('fixture');
    await tester.pumpWidget(
      app(destination: UiDestination.agenda, agenda: service),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('agenda-create')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('待办').last);
    await tester.pumpAndSettle();
    final title = find.byKey(const ValueKey('agenda-title'));
    await tester.enterText(title, '回到前台后继续填写');
    await tester.pumpWidget(
      app(
        destination: UiDestination.agenda,
        agenda: service,
        connecting: true,
        route: ConnectionMode.webvpn,
        term: '',
      ),
    );
    await tester.pump();
    await tester.pumpWidget(
      app(
        destination: UiDestination.agenda,
        agenda: service,
        route: ConnectionMode.webvpn,
      ),
    );
    await tester.pumpAndSettle();
    expect(title, findsOneWidget);
    expect(tester.widget<TextFormField>(title).controller!.text, '回到前台后继续填写');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('agenda-editor-save')));
    await tester.pumpAndSettle();
    expect(backend.items.values.single.content.title, '回到前台后继续填写');
  });

  testWidgets('日程重新查询期间保留列表，完成后替换结果，换账号立即清除', (tester) async {
    final backend = MemoryAgenda();
    final service = AgendaService(backend);
    await service.openAccount('fixture');
    await service.create(
      AgendaDraft(
        content: AgendaContent(
          kind: AgendaKind.task,
          title: '保留的日程',
          allDay: false,
        ),
        exdates: [],
      ),
      AgendaTime(
        rfc3339: '2026-11-16T09:00:00+08:00',
        timezone: 'Asia/Shanghai',
      ),
    );
    await tester.pumpWidget(
      app(destination: UiDestination.agenda, agenda: service),
    );
    await tester.pumpAndSettle();
    expect(find.text('保留的日程'), findsOneWidget);
    final previous = await backend.query(backend.lastQuery!);
    final older = Completer<AgendaQueryResult>();
    final newer = Completer<AgendaQueryResult>();
    Widget recovering({int agendaEpoch = 0}) => app(
      destination: UiDestination.agenda,
      agenda: service,
      route: ConnectionMode.webvpn,
      term: '',
      agendaEpoch: agendaEpoch,
    );
    try {
      backend.gate = older;
      await tester.pumpWidget(recovering());
      final olderQuery = backend.lastQuery;
      expect(olderQuery?.term, '');
      expect(find.text('保留的日程'), findsOneWidget);
      backend.gate = newer;
      await tester.pumpWidget(recovering(agendaEpoch: 1));
      expect(backend.lastQuery, isNot(same(olderQuery)));
      newer.complete(AgendaQueryResult(entries: [], sources: []));
      await tester.pumpAndSettle();
      expect(find.text('保留的日程'), findsNothing);
      older.complete(previous);
      await tester.pumpAndSettle();
      expect(find.text('保留的日程'), findsNothing);
    } finally {
      if (!newer.isCompleted) newer.complete(previous);
      if (!older.isCompleted) older.complete(previous);
      backend.gate = null;
      await tester.pump();
    }
    await tester.pumpWidget(
      app(destination: UiDestination.agenda, agenda: service),
    );
    await tester.pumpAndSettle();
    expect(find.text('保留的日程'), findsOneWidget);
    await tester.pumpWidget(
      app(destination: UiDestination.agenda, account: 'other'),
    );
    await tester.pumpAndSettle();
    expect(find.text('保留的日程'), findsNothing);
  });

  testWidgets('同账号替换云打印服务时保留排序，旧列表不结束新读取', (tester) async {
    final old = PrintService();
    final next = PrintService()..readGate = Completer<List<PrintDocument>>();
    final oldRead = Completer<List<PrintDocument>>();
    Widget shell(PrintService service, {bool connecting = false}) => app(
      destination: UiDestination.campus,
      print: CloudPrintAccess(service: service),
      connecting: connecting,
    );
    const oldFile = PrintDocument(
      id: 'old',
      name: '旧列表.pdf',
      date: '20261129',
      time: '100000',
      expired: false,
    );
    const morning = PrintDocument(
      id: 'morning',
      name: '上午.pdf',
      date: '20261130',
      time: '100000',
      expired: false,
    );
    const afternoon = PrintDocument(
      id: 'afternoon',
      name: '下午.pdf',
      date: '20261130',
      time: '150000',
      expired: false,
    );
    try {
      await tester.pumpWidget(shell(old));
      await tester.pumpAndSettle();
      await tester.tap(find.text('图书馆云打印'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('排序'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckedPopupMenuItem<bool>, '从旧到新'));
      await tester.pumpAndSettle();

      old.readGate = oldRead;
      await tester.tap(find.byTooltip('刷新列表'));
      await tester.pump();
      expect(old.documentReads, 2);
      await tester.pumpWidget(shell(next, connecting: true));
      await tester.pumpWidget(shell(next));
      expect(next.documentReads, 1);
      oldRead.complete([oldFile]);
      await tester.pump();
      expect(find.text(oldFile.name), findsNothing);
      for (final label in ['选择文件', '刷新列表']) {
        expect(
          tester
              .widget<IconButton>(
                find.byWidgetPredicate(
                  (w) => w is IconButton && w.tooltip == label,
                ),
              )
              .onPressed,
          isNull,
        );
      }

      next.readGate!.complete([afternoon, morning]);
      await tester.pumpAndSettle();
      expect(find.text(oldFile.name), findsNothing);
      expect(find.text(afternoon.name), findsOneWidget);
      expect(
        tester.getTopLeft(find.text(morning.name)).dy,
        lessThan(tester.getTopLeft(find.text(afternoon.name)).dy),
      );
    } finally {
      if (!oldRead.isCompleted) oldRead.complete([]);
      if (!next.readGate!.isCompleted) next.readGate!.complete([]);
      await tester.pump();
    }
  });

  for (final (changeAccount, replaceService, label) in [
    (false, false, '恢复连接后继续显示打印设置'),
    (false, true, '更换同账号服务后使用新服务上传'),
    (true, false, '切换账号停止上传'),
  ]) {
    testWidgets('选文件时$label', (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final service = PrintService();
      final restored = replaceService ? PrintService() : service;
      final selected = Completer<List<PrintSource>>();
      var released = 0;
      final opened = <String>[];
      Future<List<PrintSource>> pick() => selected.future;
      await tester.pumpWidget(
        app(
          destination: UiDestination.campus,
          print: CloudPrintAccess(service: service, pickFiles: pick),
          onFeatureOpened: opened.add,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('图书馆云打印'));
      await tester.pumpAndSettle();
      expect(opened, ['cloud_print']);
      await tester.tap(find.byTooltip('上传文件'));
      await tester.pump();
      await tester.pumpWidget(
        app(
          destination: UiDestination.campus,
          print: CloudPrintAccess(service: restored, pickFiles: pick),
          connecting: true,
          account: changeAccount ? 'other' : 'fixture',
        ),
      );
      await tester.pump();
      await tester.pumpWidget(
        app(
          destination: UiDestination.campus,
          print: CloudPrintAccess(service: restored, pickFiles: pick),
          account: changeAccount ? 'other' : 'fixture',
        ),
      );
      selected.complete([
        PrintSource(
          path: '/synthetic/a.pdf',
          name: 'a.pdf',
          release: () async {
            released++;
          },
        ),
      ]);
      await tester.pumpAndSettle();
      expect(service.uploads, 0);
      if (changeAccount) {
        expect(find.text('确认上传'), findsNothing);
      } else {
        expect(find.text('确认上传'), findsOneWidget);
        await tester.tap(find.text('确认上传'));
        await tester.pumpAndSettle();
        expect(restored.uploads, 1);
        if (replaceService) expect(service.uploads, 0);
      }
      expect(released, 1);
    });
  }
}

class PrintService implements CloudPrintService {
  int uploads = 0;
  int documentReads = 0;
  Completer<List<PrintDocument>>? readGate;
  @override
  bool get isCurrent => true;
  @override
  Future<List<PrintDocument>> documents({required bool scans}) async {
    documentReads++;
    if (readGate case final gate?) return gate.future;
    return [];
  }

  @override
  Future<List<UiError?>> upload(
    List<PrintSource> sources,
    PrintOptions options,
  ) async {
    uploads++;
    return [for (final _ in sources) null];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
