import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/home_todos.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

import 'home_shell_harness.dart';
import 'typed_resources.dart';

Future<void> openGrade(WidgetTester tester) async {
  final card = find.widgetWithText(Card, FeatureId.grades.title);
  await tester.ensureVisible(card);
  await tester.tap(card);
  await tester.pumpAndSettle();
}

Future<void> mount(
  WidgetTester tester, {
  UiDestination tab = UiDestination.home,
  String username = 'synthetic',
  List<FeatureQuery>? queries,
  AgendaService? service,
  Clock? homeClock,
  HomeTodoReader? project,
  Future<ActionResult> Function(WriteOperation, int)? onBykcCourseAction,
  Future<void> Function()? onResetNetworkRouting,
  String? bykcCourse,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(402, 874);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final client = FakeBridgeSessionClient();
  final store = fixtureStore(client);
  if (bykcCourse != null) {
    client.remoteDynamicData[catalogKey] = fixtureCatalog(bykcCourse);
  }
  client.onFetchDynamicSlot = (key, _, _) async {
    if (key case ScheduleWeekKey(:final term, :final week)) {
      queries?.add(
        FeatureQuery(
          view: FeatureQueryView.scheduleWeek,
          term: term,
          week: week,
        ),
      );
    }
    return client.remoteDynamicData[key] ?? client.defaultDynamicValue(key);
  };
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: HomeShellHarness(
        project: project ?? homeTodoFixture,
        fixture: ShellFixture(
          user: UserSummary(username: username),
          initialDestination: tab,
          agenda: AgendaAccess(service: service, term: ''),
          homeClock: homeClock,
          onBykcCourseAction: onBykcCourseAction,
          onResetNetworkRouting: onResetNetworkRouting,
          store: store,
          snapshots: resolvedHomeSnapshots(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
