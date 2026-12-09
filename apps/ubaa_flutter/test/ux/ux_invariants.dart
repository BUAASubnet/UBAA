import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 真实用户体验通用不变量断言工具。
///
/// 不测组件内部实现细节，只断言用户在屏幕上真正看到和感受到的硬性底线：
/// 1. 单一加载指示器（绝不允许顶栏刷新转圈 + 正文加载条同时转）
/// 2. 加载条几何位置正确（顶对齐在内容区顶部，不掉到屏幕正中央，不双重缩进）
/// 3. 不出现孤立居中转圈（已统一 M3 顶部进度条）
/// 4. 下拉刷新期间保留原内容，不白屏闪烁
/// 5. 绝不向用户裸露 Rust/FRB/异常堆栈等内部错误文案
/// 6. 零布局溢出或渲染异常

/// 返回当前视口内所有真正可见、正在渲染的进度指示器及其屏幕矩形。
List<({Widget widget, Rect rect, bool inHeader})> visibleActiveLoaders(
  WidgetTester tester,
) {
  final viewport =
      Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio;
  final result = <({Widget widget, Rect rect, bool inHeader})>[];
  final candidates = <Element>[
    ...find.byType(LinearProgressIndicator).evaluate(),
    ...find.byType(CircularProgressIndicator).evaluate(),
    ...find.byType(RefreshProgressIndicator).evaluate(),
  ];
  for (final element in candidates) {
    if (!_isElementEffectivelyVisible(element)) continue;
    final renderObject = element.renderObject;
    if (renderObject is! RenderBox || !renderObject.hasSize) continue;
    final size = renderObject.size;
    if (size.width <= 0 || size.height <= 0) continue;
    final topLeft = renderObject.localToGlobal(Offset.zero);
    final rect = topLeft & size;
    if (!rect.overlaps(viewport)) continue;
    final inHeader =
        _hasAncestorOfType(element, AppBar) ||
        _hasAncestorTypeNameContaining(element, 'SyncStatus');
    result.add((widget: element.widget, rect: rect, inHeader: inHeader));
  }
  return result;
}

bool _isElementEffectivelyVisible(Element element) {
  var visible = true;
  element.visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is Offstage && widget.offstage) {
      visible = false;
      return false;
    }
    if (widget is Visibility && !widget.visible) {
      visible = false;
      return false;
    }
    if (widget is Opacity && widget.opacity <= 0.01) {
      visible = false;
      return false;
    }
    if (widget is AnimatedOpacity && widget.opacity <= 0.01) {
      visible = false;
      return false;
    }
    if (widget is FadeTransition && widget.opacity.value <= 0.01) {
      visible = false;
      return false;
    }
    return true;
  });
  return visible;
}

bool _hasAncestorOfType(Element element, Type targetType) {
  var found = false;
  element.visitAncestorElements((ancestor) {
    if (ancestor.widget.runtimeType == targetType) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

bool _hasAncestorTypeNameContaining(Element element, String token) {
  var found = false;
  element.visitAncestorElements((ancestor) {
    if (ancestor.widget.runtimeType.toString().contains(token)) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

/// 不变量 1：同一瞬间屏幕上活跃的加载指示器最多只能有 1 个。
void expectSingleActiveLoader(
  WidgetTester tester, {
  required String screen,
  bool requireOne = false,
}) {
  final loaders = visibleActiveLoaders(tester);
  final desc = loaders
      .map(
        (item) =>
            '${item.widget.runtimeType}(inHeader=${item.inHeader}, rect=${item.rect})',
      )
      .join(', ');
  for (final item in loaders) {
    if (item.widget is LinearProgressIndicator) {
      expect(
        item.rect.height,
        inInclusiveRange(2.0, 8.0),
        reason:
            '[$screen] 线性进度条被父容器紧约束撑大（height=${item.rect.height.toStringAsFixed(1)}, '
            'rect=${item.rect}）',
      );
    }
  }
  expect(
    loaders.length,
    lessThanOrEqualTo(1),
    reason: '[$screen] 发现重复加载指示器（用户看到多处同时在转）：$desc',
  );
  if (requireOne) {
    expect(
      loaders.length,
      1,
      reason: '[$screen] 预期加载态下应有且仅有 1 个可见加载指示器，实际：${loaders.length}',
    );
  }
}

/// 不变量 2：首屏正文加载条必须顶对齐（绝不能掉到屏幕中央或出现双重横向缩进）。
void expectTopAlignedLoaderGeometry(
  WidgetTester tester, {
  required String screen,
  double maxTopRatio = 0.36,
  double maxHorizontalInset = 56,
}) {
  final viewportSize = tester.view.physicalSize / tester.view.devicePixelRatio;
  final bodyLinear = visibleActiveLoaders(tester)
      .where((item) => !item.inHeader && item.widget is LinearProgressIndicator)
      .toList(growable: false);
  expect(
    bodyLinear,
    isNotEmpty,
    reason: '[$screen] 预期首屏加载时应显示顶部线性进度条（LoadingPlaceholder）',
  );
  final rect = bodyLinear.first.rect;
  expect(
    rect.height,
    inInclusiveRange(2.0, 8.0),
    reason:
        '[$screen] 线性加载条高度异常（疑似被紧约束撑大：height=${rect.height.toStringAsFixed(1)}, '
        'rect=$rect）',
  );
  expect(
    rect.top,
    lessThanOrEqualTo(viewportSize.height * maxTopRatio),
    reason:
        '[$screen] 加载进度条位置偏低/居中（top=${rect.top.toStringAsFixed(1)}, '
        'screenHeight=${viewportSize.height.toStringAsFixed(1)}）',
  );
  expect(
    rect.left,
    lessThanOrEqualTo(maxHorizontalInset),
    reason:
        '[$screen] 加载进度条左侧缩进过大（疑似双重 padding：left=${rect.left.toStringAsFixed(1)}）',
  );
  expect(
    viewportSize.width - rect.right,
    lessThanOrEqualTo(maxHorizontalInset),
    reason:
        '[$screen] 加载进度条右侧缩进过大（疑似双重 padding：rightInset='
        '${(viewportSize.width - rect.right).toStringAsFixed(1)}）',
  );
  expect(
    rect.width,
    greaterThanOrEqualTo(viewportSize.width * 0.5),
    reason: '[$screen] 加载进度条宽度过窄（width=${rect.width.toStringAsFixed(1)}）',
  );
}

/// 不变量 3：正文区域不应使用悬空居中的整页转圈图标替代 M3 线性进度条（允许按钮/列表行内 <=22px 微型指示）。
void expectNoBodyCenteredSpinner(
  WidgetTester tester, {
  required String screen,
}) {
  final bodyCircular = visibleActiveLoaders(tester)
      .where(
        (item) =>
            !item.inHeader &&
            item.widget is CircularProgressIndicator &&
            item.widget is! RefreshProgressIndicator &&
            (item.rect.width >= 24 || item.rect.height >= 24),
      )
      .toList(growable: false);
  expect(
    bodyCircular,
    isEmpty,
    reason: '[$screen] 正文区域出现旧式居中 CircularProgressIndicator：$bodyCircular',
  );
}

/// 不变量 4：页面文字绝不能向用户裸露底层异常或技术实现细节。
void expectNoRawErrorLeak(WidgetTester tester, {required String screen}) {
  const forbidden = <String>[
    'BridgeError',
    'AnyhowException',
    'Panicked',
    'Exception:',
    'StackTrace',
    'frb_',
    'ubaa_core::',
    'LateInitializationError',
    'Null check operator',
  ];
  for (final element in find.byType(Text).evaluate()) {
    if (!_isElementEffectivelyVisible(element)) continue;
    final textWidget = element.widget as Text;
    final content = textWidget.data ?? textWidget.textSpan?.toPlainText() ?? '';
    for (final marker in forbidden) {
      expect(
        content.contains(marker),
        isFalse,
        reason: '[$screen] 页面向用户暴露了内部错误细节（命中 $marker）：$content',
      );
    }
  }
}

/// 不变量 5：零 Flutter 布局溢出或框架异常。
void expectNoFrameworkException(WidgetTester tester, {required String screen}) {
  final exception = tester.takeException();
  expect(
    exception,
    isNull,
    reason: '[$screen] 渲染或交互期间抛出 Flutter 框架异常：$exception',
  );
}

/// 一次性执行某页面首屏加载态的全部用户体验不变量。
void expectCleanInitialLoadingExperience(
  WidgetTester tester, {
  required String screen,
  double maxTopRatio = 0.36,
  double maxHorizontalInset = 56,
}) {
  expectNoFrameworkException(tester, screen: screen);
  expectSingleActiveLoader(tester, screen: screen, requireOne: true);
  expectTopAlignedLoaderGeometry(
    tester,
    screen: screen,
    maxTopRatio: maxTopRatio,
    maxHorizontalInset: maxHorizontalInset,
  );
  expectNoBodyCenteredSpinner(tester, screen: screen);
  expectNoRawErrorLeak(tester, screen: screen);
}

/// 一次性执行某页面稳态（已加载/空态/错误态）的全部用户体验不变量。
void expectCleanSettledExperience(
  WidgetTester tester, {
  required String screen,
}) {
  expectNoFrameworkException(tester, screen: screen);
  expectSingleActiveLoader(tester, screen: screen);
  expectNoBodyCenteredSpinner(tester, screen: screen);
  expectNoRawErrorLeak(tester, screen: screen);
}
