part of 'shell.dart';

extension _ShellCourseHub on _UbaaMainShellState {
  bool get _hubVisible =>
      (_selectedIndex == UiDestination.study.index && _atActiveRoot) ||
      _activeRouteInfo is CourseHubRouteInfo;

  void _openHub(CourseHubPage page, [String? key, UiDestination? targetTab]) {
    final hub = _host.courseHub;
    if (_writeBusy || hub == null) return;
    if (page == CourseHubPage.course && (key == null || key.isEmpty)) return;
    final snapshot = hub.value;
    if (key != null && !snapshot.courses.any((item) => item.key == key)) return;
    final term = snapshot.termCode;
    if (targetTab != null) {
      _selectTab(targetTab.index, popToRoot: true);
    } else {
      _navigationGeneration++;
      _widgetAgendaDate = null;
    }
    final tab = targetTab ?? _activeTab;
    _runOnTabNavigator(tab, (navigator) {
      if (_host.courseHub == null) return;
      _host.onFeatureOpened?.call('course_hub');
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
  }) => Builder(
    builder: (context) {
      _ShellEnvScope.depend(context);
      final hub = _host.courseHub;
      if (hub == null) {
        return _buildCourseHubShell(
          context,
          page: page,
          courseKey: courseKey,
          term: term,
          snapshot: null,
        );
      }
      return ValueListenableBuilder<CourseHubSnapshot>(
        valueListenable: hub,
        builder: (context, snapshot, _) => _buildCourseHubShell(
          context,
          page: page,
          courseKey: courseKey,
          term: term,
          snapshot: snapshot,
        ),
      );
    },
  );

  Widget _buildCourseHubShell(
    BuildContext context, {
    required CourseHubPage page,
    required String? courseKey,
    required String? term,
    required CourseHubSnapshot? snapshot,
  }) {
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final touchRefresh = uiIsTouchPlatform(context);
    final title = page.pageTitle(snapshot, courseKey);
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
          body: snapshot == null
              ? const Center(child: Text('课程数据暂不可用'))
              : page.build(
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
  }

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
      onFeatureTap: _openFeatureList,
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
