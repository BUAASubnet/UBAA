part of 'shell.dart';

extension _ShellCourseHub on _UbaaMainShellState {
  /// 课程主页的标题用课程名；找不到课程时退回页面名。
  String? get _hubTitle =>
      _hubPage?.pageTitle(_host.courseHub?.value, _courseKey);

  void _openHub(CourseHubPage page, [String? key]) {
    if (_writeBusy || _host.courseHub == null) return;
    final snapshot = _host.courseHub!.value;
    if (key != null && !snapshot.courses.any((item) => item.key == key)) return;
    _selectTab(UiDestination.study.index);
    _changeNavigation(() {
      _hubPage = page;
      _courseKey = key;
      _courseTerm = snapshot.termCode;
    });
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

  Widget _buildHubPage() => ValueListenableBuilder(
    valueListenable: _host.courseHub!,
    builder: (_, snapshot, _) => _hubPage!.build(
      snapshot,
      courseKey: _courseKey,
      term: _courseTerm,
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
  );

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
