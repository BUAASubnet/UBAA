import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// 直接通知 binding 时，测试要补齐平台生命周期消息通常会经过的中间状态。
extension TestAppLifecycle on WidgetTester {
  void hideApp({bool pause = false}) {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    if (pause) {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    }
  }

  /// 窗口重新可见时可以尚未获得焦点。
  void showApp({bool resume = true}) {
    if (binding.lifecycleState == AppLifecycleState.paused) {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    }
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    if (resume) {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
  }
}
