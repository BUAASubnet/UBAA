part of 'shell.dart';

extension _ShellCourseHub on _UbaaMainShellState {
  bool get _hubVisible =>
      !_wideAbout &&
      _selectedIndex == UiDestination.study.index &&
      _atActiveRoot;

  void _openHub(CourseHubPage page, [String? key]) {
    if (_writeBusy || _host.courseHub == null) return;
    final snapshot = _host.courseHub!.value;
    if (key != null && !snapshot.courses.any((item) => item.key == key)) return;
    final term = snapshot.termCode;
    _selectTab(UiDestination.study.index);
    _runOnTabNavigator(UiDestination.study, (navigator) {
      unawaited(
        navigator.push(
          shellRoute<void>(
            context: navigator.context,
            settings: RouteSettings(
              name: 'course-hub:${page.name}:${key ?? ''}',
              arguments: CourseHubRouteInfo(page, key),
            ),
            builder: (routeContext) => _buildCourseHubRoute(
              routeContext,
              page: page,
              courseKey: key,
              term: term,
            ),
          ),
        ),
      );
    });
  }

  Widget _buildCourseHubRoute(
    BuildContext context, {
    required CourseHubPage page,
    required String? courseKey,
    required String? term,
  }) => ValueListenableBuilder<CourseHubSnapshot>(
    valueListenable: _host.courseHub!,
    builder: (context, snapshot, _) {
      final wide = MediaQuery.sizeOf(context).width >= 600;
      final touchRefresh = uiIsTouchPlatform(context);
      final title = page.pageTitle(snapshot, courseKey);
      return Builder(
        builder: (context) {
          _ShellEnvScope.depend(context);
          return PopScope<void>(
            canPop: !_writeBusy,
            child: Material(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: uiShellPane(
                maxWidth: UbaaTheme.pageMaxWidth,
                wide: wide,
                header:
                    _buildHeaderSpec(
                      touchRefresh: touchRefresh,
                      goBack: () {
                        if (!_writeBusy) Navigator.of(context).maybePop();
                      },
                    ).build(
                      context,
                      wide: wide,
                      atRoot: false,
                      feature: null,
                      rootTitle: title,
                      refreshAction: _courseHubRefreshAction,
                    ),
                body: page.build(
                  snapshot,
                  courseKey: courseKey,
                  term: term,
                  callbacks: CourseHubCallbacks(
                    onOpenAssignment: _openHomeNavigation,
                    onOpenFeature: _openFeatureList,
                    onRefresh: _courseHubRefreshAction,
                    onSetJudgeLink: _host.setCourseHubJudgeLink,
                    classroomAccess: _host.classroomAccess,
                    filesAccess: _host.spocFiles,
                    onFetchSigninQr: _host.signin.fetchQr,
                    onSaveSigninQr: _host.signin.saveQr,
                    onCheckSigninStatus: _host.signin.checkStatus,
                    agendaAccess: _host.agenda,
                    courseHub: _host.courseHub,
                  ),
                ),
              ),
            ),
          );
        },
      );
    },
  );

  Future<void> Function()? get _courseHubRefreshAction {
    final refresh = _host.refreshCourseHub;
    return refresh == null
        ? null
        : () => _joinRefresh(UiDestination.study, refresh);
  }

  Widget _buildStudyRoot() {
    Widget buildGrid(HomeState? homeState) => FeatureGridView(
      features: UiDestination.study.features,
      homeState: homeState,
      snapshots: _host.snapshots,
      onFeatureTap: _openFeatureList,
      onRetryFeature: _host.retryFeature,
    );
    final grid = _host.homeStateListenable != null
        ? ValueListenableBuilder<HomeState>(
            valueListenable: _host.homeStateListenable!,
            builder: (_, homeState, _) => buildGrid(homeState),
          )
        : buildGrid(_host.homeState);
    return buildStudyRoot(
      grid: grid,
      courseHub: _host.courseHub,
      onOpenFeature: _openFeatureList,
      onRefresh: _courseHubRefreshAction,
      onCourse: (key) => _openHub(CourseHubPage.course, key),
      onAssignments: () => _openHub(CourseHubPage.assignments),
      onSources: () => _openHub(CourseHubPage.sources),
    );
  }

  void _openCourseEntry(String key) {
    if (mounted) _openHub(CourseHubPage.course, key);
  }

  Widget _courseEntries(String? term, Widget child) => CourseHubEntries.wrap(
    _host.courseHub,
    term,
    child,
    _openCourseEntry,
    ensureLoaded: _host.onEnterCourseHub,
  );
}
