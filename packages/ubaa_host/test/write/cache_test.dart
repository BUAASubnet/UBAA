import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/navigation.dart' show openFeature;
import 'package:ubaa_test_support/recovery.dart' as startup;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('直接选课只调用一次提交，并发连点受阻且回读失败不丢失状态', (tester) async {
    final writeGate = Completer<ActionResult>();
    final readbackGate = Completer<Object?>();
    var reads = 0;
    final client = FakeBridgeSessionClient()
      ..savedSession = true
      ..onFetchCoreSlot = (id, _, _) async {
        if (id != CoreSlotId.bykcChosen) return null;
        reads++;
        if (reads == 1) {
          return const FeatureResult.success(
            summary: '博雅课程',
            details: <FeatureDetail>[
              FeatureDetail(
                title: '合成博雅',
                actions: <FeatureAction>[
                  BykcSelectAction(
                    courseId: 42,
                    eligibility: ActionEligibility.allowed,
                  ),
                ],
              ),
            ],
          );
        }
        return readbackGate.future;
      }
      ..onFetchDynamicSlot = (key, _, _) async {
        reads++;
        if (reads == 1) {
          return const FeatureResult.success(
            summary: '博雅课程',
            details: <FeatureDetail>[
              FeatureDetail(
                title: '合成博雅',
                actions: <FeatureAction>[
                  BykcSelectAction(
                    courseId: 42,
                    eligibility: ActionEligibility.allowed,
                  ),
                ],
              ),
            ],
          );
        }
        return readbackGate.future;
      }
      ..onWrite = (_) => writeGate.future;
    final adapter = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    final accounts = await startup.widgetAccounts(tester);
    await tester.pumpWidget(
      buildTestHost(
        backend: adapter,
        localAccountStore: accounts,
        initialDestination: UiDestination.study,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.bykc);
    expect(find.widgetWithText(OutlinedButton, '选课'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '选课'));
    await tester.pump();
    expect(client.writeOperations, <WriteOperation>[
      WriteOperation.bykcSelectCourse,
    ]);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '选课中…'))
          .onPressed,
      isNull,
    );

    writeGate.complete(
      const ActionResult(
        operation: WriteOperation.bykcSelectCourse,
        success: true,
        message: '已选课',
      ),
    );
    await tester.pump();
    readbackGate.completeError(
      const BackendException(UbaaErrorCode.networkError),
    );
    await tester.pumpAndSettle();
    expect(client.writeOperations, <WriteOperation>[
      WriteOperation.bykcSelectCourse,
    ]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
