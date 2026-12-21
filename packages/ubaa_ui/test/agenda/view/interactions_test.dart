import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/agenda/list_content.dart';
import '../flow_test.dart' show app, opened;
import '../support.dart';
import 'view_modes_test.dart' show at, course;

Future<void> addItem(
  AgendaService service,
  String title,
  AgendaKind kind, {
  int day = 5,
}) async {
  await service.create(
    AgendaDraft(
      content: AgendaContent(
        kind: kind,
        title: title,
        allDay: false,
        start: kind == AgendaKind.event ? at(day, 9) : null,
        end: kind == AgendaKind.event ? at(day, 10) : null,
        due: kind == AgendaKind.task ? at(day, 18) : null,
      ),
      exdates: [],
    ),
    at(1, 9),
  );
}

List<String> visibleTitles(WidgetTester tester) => tester
    .widgetList<AgendaEntryTile>(find.byType(AgendaEntryTile))
    .map((tile) => tile.entry.local?.content.title ?? tile.entry.school!.title)
    .toList();

void main() {
  testWidgets('筛选面板切换课程、待办和全部，选中状态与事项一致', (tester) async {
    final backend = MemoryAgenda()..school.add(course());
    final service = await opened(backend);
    await addItem(service, '本地待办', AgendaKind.task);
    await addItem(service, '本地日程', AgendaKind.event);
    await tester.pumpWidget(app(service));
    await tester.pumpAndSettle();
    Future<void> select(String name, List<String> titles) async {
      await tester.tap(find.byTooltip('筛选日程'));
      await tester.pumpAndSettle();
      if (name == '待办') {
        await tester.tap(find.widgetWithText(SwitchListTile, '仅看待办'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<SwitchListTile>(
                find.widgetWithText(SwitchListTile, '仅看待办'),
              )
              .value,
          isTrue,
        );
      } else {
        await tester.tap(find.widgetWithText(ChoiceChip, name));
        final toggle = find.widgetWithText(SwitchListTile, '仅看待办');
        if (tester.widget<SwitchListTile>(toggle).value)
          await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, name))
              .selected,
          isTrue,
        );
      }
      await tester.tap(find.widgetWithText(FilledButton, '完成'));
      await tester.pumpAndSettle();
      expect(visibleTitles(tester), unorderedEquals(titles));
    }

    await select('课程', ['合成课程时段']);
    await select('全部', ['合成课程时段', '本地待办', '本地日程']);
    await select('待办', ['本地待办']);
    await select('全部', ['合成课程时段', '本地待办', '本地日程']);
  });
}
