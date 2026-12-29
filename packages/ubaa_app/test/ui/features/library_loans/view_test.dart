import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/library_loans/view.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart';
import 'package:ubaa_app/src/ui/write_callbacks.dart';

LibraryLoan loan({
  String id = 'loan-1',
  String title = '合成书目',
  String? author = '合成作者',
  String? loanDate = '2026-11-01',
  String? dueDate = '2026-12-01',
  int? renewTimes = 1,
  int? canRenewTimes = 2,
  LibraryLoanStatus status = LibraryLoanStatus.soon,
}) => LibraryLoan(
  id: id,
  title: title,
  author: author,
  loanDate: loanDate,
  dueDate: dueDate,
  renewTimes: renewTimes,
  canRenewTimes: canRenewTimes,
  status: status,
  location: '合成馆藏地',
);

Future<void> pump(
  WidgetTester tester, {
  required LibraryLoansReader read,
  LibraryLoanRenewStarter? renew,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.macOS),
      home: Scaffold(
        body: LibraryLoansView(read: read, renew: renew),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

ReadResult<LibraryLoans> loansResult(List<LibraryLoan> entries) =>
    ReadResult<LibraryLoans>(
      data: LibraryLoans(entries: entries, total: entries.length),
      resolvedRoute: ConnectionMode.direct,
      evidence: DataEvidence(
        accountId: 'fixture',
        origin: DataOrigin.online,
        fetchedAt: DateTime.utc(2026, 11, 17),
        complete: true,
        savedForOffline: false,
      ),
    );

class _LoanReader {
  int calls = 0;

  Future<ReadResult<LibraryLoans>> read({bool forceRefresh = false}) async {
    calls++;
    return loansResult([loan()]);
  }
}

void main() {
  for (final unknown in [false, true]) {
    testWidgets(unknown ? '续借结果未知且核对失败时撤下旧资格' : '续借成功但核对失败时撤下旧资格', (
      tester,
    ) async {
      var reads = 0;
      await pump(
        tester,
        read: ({bool forceRefresh = false}) async {
          if (++reads == 2) {
            throw const UiError(
              code: UbaaErrorCode.upstreamUnavailable,
              title: '读取失败',
              message: '暂时无法核对借阅记录',
            );
          }
          return loansResult([loan()]);
        },
        renew: (_) async {
          if (unknown) {
            throw const UiError(
              code: UbaaErrorCode.outcomeUnknown,
              title: '续借结果未知',
              message: '请核对借阅记录',
            );
          }
          return const ActionResult(
            operation: WriteOperation.libraryLoanRenew,
            success: true,
            message: '续借成功',
          );
        },
      );
      final button = find.widgetWithText(FilledButton, '续借');
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      if (!unknown) expect(find.textContaining('续借已成功'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      expect(reads, 3);
    });
  }

  testWidgets('展示书名、作者、日期、续借次数和状态', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 17, 9)), () async {
      await pump(
        tester,
        read: ({bool forceRefresh = false}) async => loansResult([loan()]),
      );
      expect(find.text('合成书目'), findsOneWidget);
      expect(find.text('合成作者'), findsOneWidget);
      expect(find.text('即将到期'), findsOneWidget);
      expect(find.textContaining('12月1日'), findsOneWidget);
      expect(find.text('续借 1 次'), findsOneWidget);
      expect(find.text('可续借 2 次'), findsOneWidget);
      expect(find.text('馆藏地'), findsOneWidget);
      expect(find.text('合成馆藏地'), findsOneWidget);
      expect(find.text('共 1 本在借'), findsOneWidget);
    });
  });

  testWidgets('空列表显示固定空状态', (tester) async {
    await pump(
      tester,
      read: ({bool forceRefresh = false}) async => loansResult(const []),
    );
    expect(find.text('暂无待还图书'), findsOneWidget);
  });

  testWidgets('读取失败提供重试并恢复列表', (tester) async {
    var calls = 0;
    await pump(
      tester,
      read: ({bool forceRefresh = false}) async {
        calls++;
        if (calls == 1) {
          throw const UiError(
            code: UbaaErrorCode.upstreamUnavailable,
            title: '读取失败',
            message: '合成读取失败',
          );
        }
        return loansResult([loan()]);
      },
    );
    expect(find.text('借阅记录读取失败'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('合成书目'), findsOneWidget);
    expect(calls, 2);
  });

  testWidgets('续借成功后重新读取并更新应还日期和次数', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 17, 9)), () async {
      var current = loan();
      LibraryLoanRenewRequest? renewed;
      final requests = <bool>[];
      await pump(
        tester,
        read: ({bool forceRefresh = false}) async {
          requests.add(forceRefresh);
          return loansResult([current]);
        },
        renew: (selected) async {
          renewed = selected;
          current = loan(
            dueDate: '2027-01-05',
            renewTimes: 2,
            canRenewTimes: 1,
          );
          return const ActionResult(
            operation: WriteOperation.libraryLoanRenew,
            success: true,
            message: '续借成功',
          );
        },
      );
      await tester.tap(find.widgetWithText(FilledButton, '续借'));
      await tester.pumpAndSettle();
      expect(renewed?.loanId, 'loan-1');
      expect(renewed?.dueDate, loan().dueDate);
      expect(renewed?.renewTimes, loan().renewTimes);
      expect(renewed?.canRenewTimes, loan().canRenewTimes);
      expect(find.textContaining('1月5日'), findsWidgets);
      expect(find.text('续借 2 次'), findsOneWidget);
      expect(find.text('可续借 1 次'), findsOneWidget);
      expect(find.textContaining('续借成功'), findsWidgets);
      expect(requests, [false, true]);
    });
  });

  testWidgets('续借失败直接展示原因且不自动刷新或重发', (tester) async {
    var reads = 0;
    var renews = 0;
    await pump(
      tester,
      read: ({bool forceRefresh = false}) async {
        reads++;
        return loansResult([loan()]);
      },
      renew: (_) async {
        renews++;
        return const ActionResult(
          operation: WriteOperation.libraryLoanRenew,
          success: false,
          message: '不可续借：已达到上限',
        );
      },
    );
    await tester.tap(find.widgetWithText(FilledButton, '续借'));
    await tester.pumpAndSettle();
    expect(renews, 1);
    expect(reads, 1);
    expect(find.text('不可续借：已达到上限'), findsOneWidget);
  });

  testWidgets('续借提交期间按钮防重入，且续借后可继续正常刷新', (tester) async {
    final stale = Completer<ReadResult<LibraryLoans>>();
    final fresh = Completer<ReadResult<LibraryLoans>>();
    final pendingRenewal = Completer<ActionResult>();
    var current = loan();
    var reads = 0;
    var renews = 0;
    await pump(
      tester,
      read: ({bool forceRefresh = false}) async => switch (++reads) {
        1 => loansResult([current]),
        2 => await stale.future,
        _ => await fresh.future,
      },
      renew: (_) {
        renews++;
        return pendingRenewal.future;
      },
    );
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    expect(reads, 2);
    await tester.tap(find.widgetWithText(FilledButton, '续借'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '处理中'));
    await tester.pump();
    expect(renews, 1);

    current = loan(renewTimes: 2);
    pendingRenewal.complete(
      const ActionResult(
        operation: WriteOperation.libraryLoanRenew,
        success: true,
        message: '续借成功',
      ),
    );
    await tester.pump();
    stale.complete(loansResult([loan()]));
    await tester.pump();
    final refresh = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == '刷新',
    );
    expect(tester.widget<IconButton>(refresh).onPressed, isNull);
    fresh.complete(loansResult([loan(renewTimes: 3)]));
    await tester.pumpAndSettle();
    expect(find.text('续借 3 次'), findsOneWidget);
  });

  testWidgets('宿主重建后同一读取回调保留在途续借', (tester) async {
    final reader = _LoanReader();
    final pendingRenewal = Completer<ActionResult>();
    var calls = 0;
    await pump(
      tester,
      read: ({bool forceRefresh = false}) async =>
          loansResult([loan(renewTimes: calls == 0 ? 1 : 2)]),
      renew: (_) {
        calls++;
        return pendingRenewal.future;
      },
    );
    await tester.tap(find.widgetWithText(FilledButton, '续借'));
    await tester.pump();

    await pump(tester, read: reader.read, renew: (_) => pendingRenewal.future);
    expect(reader.calls, 1);
    pendingRenewal.complete(
      const ActionResult(
        operation: WriteOperation.libraryLoanRenew,
        success: true,
        message: '续借成功',
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, 1);
  });

  testWidgets('不可续借时按钮禁用', (tester) async {
    await pump(
      tester,
      read: ({bool forceRefresh = false}) async =>
          loansResult([loan(renewTimes: 3, canRenewTimes: 0)]),
    );
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '续借'),
    );
    expect(button.onPressed, isNull);
    expect(find.text('不可续借'), findsOneWidget);
  });

  testWidgets('槽位已有新鲜数据时直接展示且跳过重复读取，过期时保留内容刷新', (tester) async {
    final now = DateTime(2026, 11, 17, 9);
    await withClock(Clock.fixed(now), () async {
      final store = ResourceStore(now: () => now);
      addTearDown(store.dispose);
      final slot = store.dynamicSlot<ReadResult<LibraryLoans>>(
        const LibraryLoansKey(),
      );
      slot.seed(
        loansResult([loan(title: '缓存书目')]),
        updatedAt: now,
        stale: false,
      );
      var reads = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryLoansView(
              slot: slot,
              read: ({bool forceRefresh = false}) async {
                reads++;
                return loansResult([loan(title: '最新书目')]);
              },
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('缓存书目'), findsOneWidget);
      expect(find.byType(LoadingPlaceholder), findsNothing);
      expect(reads, 0);

      slot.markStale();
      final pending = Completer<ReadResult<LibraryLoans>>();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryLoansView(
              slot: slot,
              read: ({bool forceRefresh = false}) {
                reads++;
                return pending.future;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('缓存书目'), findsOneWidget);
      expect(find.byType(LoadingPlaceholder), findsNothing);
      expect(reads, 1);
      pending.complete(loansResult([loan(title: '最新书目')]));
      await tester.pumpAndSettle();
      expect(find.text('最新书目'), findsOneWidget);
    });
  });
}
