import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';

import '../editor/pickers_support.dart';
import '../flow_test.dart' show app, opened;
import '../support.dart';
import 'adaptive_test.dart' show viewport;

void main() {
  for (final closeEditor in [false, true]) {
    testWidgets(closeEditor ? '编辑器卸载后静默丢弃共享绑定拒绝' : '命令端换绑后保存无日期待办会提示并保留草稿', (
      tester,
    ) async {
      viewport(tester, const Size(1600, 1000));
      final backend = _SharedAgenda();
      final service = await opened(backend);
      await tester.pumpWidget(app(service));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('agenda-create')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('待办').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SwitchListTile, '无日期待办'));
      final title = find.byKey(const ValueKey('agenda-title'));
      await tester.enterText(title, '无日期草稿');
      final originalQuery = backend.lastQuery;
      // 命令端更新持久绑定，GUI 仍持有打开编辑器时的绑定。
      backend.persistentAccount = 'other';
      try {
        await saveAgendaEditor(tester);
        expect(backend.attempts, 1);
        expect(backend.lastQuery, same(originalQuery));
        if (closeEditor) {
          expect(
            tester
                .widget<TextButton>(find.widgetWithText(TextButton, '取消'))
                .onPressed,
            isNull,
          );
          Navigator.of(tester.element(title)).pop();
          await tester.pumpAndSettle();
          expect(title, findsNothing);
        }
        backend.deliverRejection.complete();
        await tester.pumpAndSettle();
        final hint = find.text('登录状态或网络已变化，请刷新后再试');
        if (closeEditor) {
          expect(hint, findsNothing);
          expect(tester.takeException(), isNull);
        } else {
          expect(tester.widget<TextFormField>(title).controller!.text, '无日期草稿');
          expect(hint, findsWidgets);
        }
        expect(backend.attempts, 1);
        expect(backend.writes, 0);
      } finally {
        if (!backend.deliverRejection.isCompleted) {
          backend.deliverRejection.complete();
        }
        await tester.pump();
      }
    });
  }
}

class _SharedAgenda extends MemoryAgenda {
  final deliverRejection = Completer<void>();
  late String guiAccount;
  String persistentAccount = 'synthetic';
  int attempts = 0;

  @override
  Future<void> openAccount(String accountId) async {
    guiAccount = accountId;
  }

  @override
  Future<AgendaItem> create(AgendaDraft draft, AgendaTime now) async {
    attempts++;
    if (guiAccount != persistentAccount) {
      await deliverRejection.future;
      throw const AgendaException(AgendaFailure.superseded);
    }
    return super.create(draft, now);
  }
}
