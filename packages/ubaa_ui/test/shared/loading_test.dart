import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/src/shared/loading.dart';

void main() {
  testWidgets('紧凑加载占位显示线性进度条并带无障碍语义标签', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: LoadingPlaceholder(compact: true)),
      ),
    );
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.bySemanticsLabel('正在加载'), findsOneWidget);
  });

  testWidgets('常规面板加载占位显示线性进度条并带无障碍语义标签', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: LoadingPlaceholder())),
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.bySemanticsLabel('正在加载'), findsOneWidget);
  });
}
