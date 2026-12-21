import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import 'home_shell_harness.dart';
import 'package:ubaa_test_support/home_todos.dart';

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
  List<FeatureDetail>? bykcDetails,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(402, 874);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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
          snapshots: {
            for (final id in FeatureId.values)
              id: FeatureSnapshot(
                feature: id,
                status: FeatureLoadStatus.success,
                details: id == FeatureId.bykc && bykcDetails != null
                    ? bykcDetails
                    : [FeatureDetail(title: '合成${id.title}')],
              ),
          },
          onFeatureQuery: (_, query) async {
            queries?.add(query);
          },
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
