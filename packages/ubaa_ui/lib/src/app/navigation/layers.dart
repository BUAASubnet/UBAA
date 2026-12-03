import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../features/bhpan/view.dart';
import '../../features/bhpan/write_flow.dart';
import '../../features/cloud_print/access.dart';
import '../../features/cloud_print/view.dart';
import '../../features/finance/view.dart';
import '../../features/health_cloud/view.dart';
import '../../features/ihome/view.dart';
import '../../features/library_loans/view.dart';
import '../../shared/layout/page_transition.dart'
    show UiPageTransition, UiSecondaryRouteLayer;
import '../../theme.dart';
import '../../write_callbacks.dart' show LibraryLoanRenewStarter;
import '../about.dart';
import 'content.dart' show uiShellPane;
import 'header.dart' show uiShellHeader;

class UiShellHeaderSpec {
  const UiShellHeaderSpec({
    required this.visiblePage,
    required this.slots,
    required this.goBack,
    required this.selectTerm,
    required this.connectionStatus,
    required this.onReconnect,
    required this.onCompleteLogin,
    required this.syncStatusBuilder,
    required this.touchRefresh,
  });

  final ValueListenable<(FeatureSnapshot, String)?> visiblePage;
  final ValueListenable<Map<FeatureId, Widget>> slots;
  final VoidCallback goBack;
  final VoidCallback selectTerm;
  final String? connectionStatus;
  final VoidCallback? onReconnect;
  final ValueChanged<BuildContext>? onCompleteLogin;
  final Widget Function(FeatureId? feature, Future<void> Function()? refresh)
  syncStatusBuilder;
  final bool touchRefresh;

  AppBar build(
    BuildContext context, {
    required bool wide,
    required bool atRoot,
    required FeatureId? feature,
    required String rootTitle,
    required Future<void> Function()? refreshAction,
  }) => uiShellHeader(
    context,
    wide: wide,
    atRoot: atRoot,
    feature: feature,
    rootTitle: rootTitle,
    visiblePage: visiblePage,
    slots: slots,
    goBack: goBack,
    selectTerm: selectTerm,
    connectionStatus: connectionStatus,
    onReconnect: onReconnect,
    onCompleteLogin: onCompleteLogin,
    syncStatus: syncStatusBuilder(feature, touchRefresh ? null : refreshAction),
  );
}

class UiFeatureStackSpec {
  const UiFeatureStackSpec({
    required this.accountGeneration,
    required this.openedFeature,
    required this.persistentFeature,
    required this.visitedFeatures,
    required this.depthRevision,
    required this.readDepths,
    required this.writeBusy,
    required this.goBack,
    required this.onRefreshFeature,
    required this.buildFeaturePage,
  });

  final int accountGeneration;
  final FeatureId? openedFeature;
  final FeatureId? persistentFeature;
  final List<FeatureId> visitedFeatures;
  final ValueListenable<int> depthRevision;
  final Map<FeatureId, int> readDepths;
  final bool writeBusy;
  final VoidCallback goBack;
  final Future<void> Function()? onRefreshFeature;
  final Widget Function(FeatureId feature) buildFeaturePage;
}

class UiLibraryLoansConfig {
  const UiLibraryLoansConfig({
    required this.read,
    required this.pending,
    required this.recheck,
    required this.renew,
  });

  final LibraryLoansReader? read;
  final Set<String> pending;
  final LibraryLoanRenewStarter? recheck;
  final LibraryLoanRenewStarter? renew;
}

class UiShellPaneSpec {
  const UiShellPaneSpec({
    this.showHeader = true,
    required this.title,
    this.refresh,
    required this.body,
  });

  final bool showHeader;
  final String title;
  final Future<void> Function()? refresh;
  final Widget body;
}

/// 主壳单 Scaffold 双层布局：跨 600px 断点不重建子树，窄屏进入二级页隐藏底栏。
class UiShellLayers extends StatelessWidget {
  const UiShellLayers({
    required this.wide,
    required this.secondaryOpen,
    required this.resetEpoch,
    required this.header,
    required this.rail,
    required this.root,
    this.ephemeral,
    this.ephemeralKey,
    required this.featureStack,
    this.onEdgeSwipeBack,
    this.createButton,
    this.bottomBar,
  });

  final bool wide;
  final bool secondaryOpen;
  final int resetEpoch;
  final UiShellHeaderSpec header;
  final Widget rail;
  final UiShellPaneSpec root;
  final UiShellPaneSpec? ephemeral;
  final Object? ephemeralKey;
  final UiFeatureStackSpec featureStack;
  final VoidCallback? onEdgeSwipeBack;
  final Widget? createButton;
  final Widget? bottomBar;

  Widget? _buildFeaturePane(BuildContext context) {
    final pages = featureStack.visitedFeatures;
    if (pages.isEmpty) return null;
    final feature = featureStack.persistentFeature;
    final activeIndex = feature == null
        ? 0
        : pages.indexOf(feature).clamp(0, pages.length - 1);
    final stackChild = IndexedStack(
      key: ValueKey<int>(featureStack.accountGeneration),
      index: activeIndex,
      children: <Widget>[
        for (final item in pages)
          TickerMode(
            key: ValueKey<FeatureId>(item),
            enabled: featureStack.openedFeature == item,
            child: TooltipVisibility(
              visible: featureStack.openedFeature == item,
              child: featureStack.buildFeaturePage(item),
            ),
          ),
      ],
    );
    final initialDepth = feature != null
        ? (featureStack.readDepths[feature] ?? 1)
        : 1;
    return uiShellPane(
      maxWidth: UbaaTheme.pageMaxWidth,
      wide: wide,
      header: header.build(
        context,
        wide: wide,
        atRoot: false,
        feature: feature,
        rootTitle: '',
        refreshAction: featureStack.onRefreshFeature,
      ),
      body: ValueListenableBuilder<int>(
        valueListenable: featureStack.depthRevision,
        child: stackChild,
        builder: (context, _, child) {
          final d = feature != null
              ? (featureStack.readDepths[feature] ?? 1)
              : initialDepth;
          return UiPageTransition(
            pageKey: (feature, d),
            order: d,
            onBack:
                header.touchRefresh &&
                    featureStack.openedFeature != null &&
                    d > 1 &&
                    !featureStack.writeBusy
                ? featureStack.goBack
                : null,
            child: child!,
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rootPane = uiShellPane(
      maxWidth: UbaaTheme.pageMaxWidth,
      wide: wide,
      header: root.showHeader
          ? header.build(
              context,
              wide: wide,
              atRoot: true,
              feature: null,
              rootTitle: root.title,
              refreshAction: root.refresh,
            )
          : null,
      body: root.body,
    );
    final ephemeralSpec = ephemeral;
    final ephemeralPane = ephemeralSpec == null
        ? null
        : uiShellPane(
            maxWidth: UbaaTheme.pageMaxWidth,
            wide: wide,
            header: header.build(
              context,
              wide: wide,
              atRoot: false,
              feature: null,
              rootTitle: ephemeralSpec.title,
              refreshAction: ephemeralSpec.refresh,
            ),
            body: ephemeralSpec.body,
          );
    return Scaffold(
      floatingActionButton: createButton,
      body: Row(
        children: <Widget>[
          if (wide) rail else const SizedBox.shrink(),
          Expanded(
            key: const ValueKey<String>('feature-pages'),
            child: UiSecondaryRouteLayer(
              root: rootPane,
              secondary: ephemeralPane,
              secondaryKey: ephemeralKey,
              persistentSecondary: _buildFeaturePane(context),
              persistentActive: featureStack.openedFeature != null,
              resetEpoch: resetEpoch,
              onBack: onEdgeSwipeBack,
            ),
          ),
        ],
      ),
      bottomNavigationBar: wide || secondaryOpen ? null : bottomBar,
    );
  }
}

/// 主壳内的工具与校园服务二级页内容分发。
class UiShellUtilityBody extends StatelessWidget {
  const UiShellUtilityBody({
    required this.page,
    required this.scopeKey,
    required this.connecting,
    required this.bhpanBack,
    required this.bhpanAccess,
    required this.cloudPrintAccess,
    required this.ihomeService,
    required this.healthCloudRead,
    required this.financeService,
    required this.libraryLoans,
    required this.onLoadAppVersion,
    required this.onOpenAppLink,
  });

  final String? page;
  final Object scopeKey;
  final bool connecting;
  final BhpanBackHandle bhpanBack;
  final BhpanAccess bhpanAccess;
  final CloudPrintAccess? cloudPrintAccess;
  final IhomeService? ihomeService;
  final ReadHealthCloud? healthCloudRead;
  final FinanceService? financeService;
  final UiLibraryLoansConfig libraryLoans;
  final Future<String?> Function()? onLoadAppVersion;
  final Future<bool> Function(AppLink)? onOpenAppLink;

  @override
  Widget build(BuildContext context) => switch (page) {
    '图书馆云打印' => CloudPrintView(
      key: ValueKey(scopeKey),
      access: cloudPrintAccess,
      connecting: connecting,
    ),
    '云盘' => BhpanView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      backHandle: bhpanBack,
      access: bhpanAccess,
    ),
    'iHome' => IhomeView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      service: ihomeService,
    ),
    healthCloudTitle => HealthCloudView(read: healthCloudRead),
    '财务查询' => FinanceView(
      key: ValueKey(scopeKey),
      scopeKey: scopeKey,
      connecting: connecting,
      service: financeService,
    ),
    '当前借阅' when libraryLoans.read != null => LibraryLoansView(
      key: ValueKey(scopeKey),
      read: libraryLoans.read!,
      pending: libraryLoans.pending,
      recheck: libraryLoans.recheck,
      renew: libraryLoans.renew,
    ),
    '关于' => AboutView(loadVersion: onLoadAppVersion, openLink: onOpenAppLink),
    _ => const SizedBox.shrink(),
  };
}

/// 离屏保活槽位：失活边界构建一次以同步 visible=false 等状态，随后冻结重建，
/// 重新激活时再用最新数据重建。
class UiRetainedOffscreenSlot extends StatefulWidget {
  const UiRetainedOffscreenSlot({
    super.key,
    required this.active,
    required this.builder,
  });

  final bool active;
  final WidgetBuilder builder;

  @override
  State<UiRetainedOffscreenSlot> createState() =>
      _UiRetainedOffscreenSlotState();
}

class _UiRetainedOffscreenSlotState extends State<UiRetainedOffscreenSlot> {
  Widget? _cached;
  bool _wasActive = false;

  @override
  void didUpdateWidget(covariant UiRetainedOffscreenSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) {
      _wasActive = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.active || _cached == null || _wasActive) {
      _wasActive = false;
      _cached = widget.builder(context);
    }
    return _cached!;
  }
}
