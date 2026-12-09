part of 'shell.dart';

extension _ShellCourseHub on _UbaaMainShellState {
  /// 课程主页的标题用课程名；找不到课程时退回页面名。
  String? get _hubTitle =>
      _hubPage?.pageTitle(widget.hub.courseHub?.value, _courseKey);

  void _openHub(CourseHubPage page, [String? key]) {
    if (_writeBusy || widget.hub.courseHub == null) return;
    final snapshot = widget.hub.courseHub!.value;
    if (key != null && !snapshot.courses.any((item) => item.key == key)) return;
    _selectTab(UiDestination.study.index);
    _changeNavigation(() {
      _hubPage = page;
      _courseKey = key;
      _courseTerm = snapshot.termCode;
    });
  }

  Future<void> Function()? get _courseHubRefreshAction {
    final refresh = widget.hub.onRefreshCourseHub;
    return refresh == null
        ? null
        : () => _joinRefresh(UiDestination.study, refresh);
  }

  Widget _buildStudyRoot() {
    Widget buildGrid(HomeState? homeState) => FeatureGridView(
      features: UiDestination.study.features,
      homeState: homeState,
      snapshots: widget.reads.snapshots,
      onFeatureTap: _openFeatureList,
      onRetryFeature: widget.reads.onRetryFeature,
    );
    final grid = widget.home.homeStateListenable != null
        ? ValueListenableBuilder<HomeState>(
            valueListenable: widget.home.homeStateListenable!,
            builder: (_, homeState, _) => buildGrid(homeState),
          )
        : buildGrid(widget.home.homeState);
    return buildStudyRoot(
      grid: grid,
      courseHub: widget.hub.courseHub,
      onOpenFeature: _openFeatureList,
      onRefresh: _courseHubRefreshAction,
      onCourse: (key) => _openHub(CourseHubPage.course, key),
      onAssignments: () => _openHub(CourseHubPage.assignments),
      onSources: () => _openHub(CourseHubPage.sources),
    );
  }

  Widget _buildHubPage() => ValueListenableBuilder(
    valueListenable: widget.hub.courseHub!,
    builder: (_, snapshot, _) => _hubPage!.build(
      snapshot,
      courseKey: _courseKey,
      term: _courseTerm,
      callbacks: CourseHubCallbacks(
        onOpenAssignment: _openHomeNavigation,
        onOpenFeature: _openFeatureList,
        onRefresh: _courseHubRefreshAction,
        onSetJudgeLink: widget.hub.onSetJudgeLink,
        classroomAccess: widget.details.assignmentAccess.classroom,
        filesAccess: widget.details.assignmentAccess.files,
        onFetchSigninQr: widget.details.signinAccess.fetchQr,
        onSaveSigninQr: widget.details.signinAccess.saveQr,
        onCheckSigninStatus: widget.details.signinAccess.checkStatus,
        agendaAccess: widget.details.agenda,
        courseHub: widget.hub.courseHub,
      ),
    ),
  );

  void _openCourseEntry(String key) {
    if (mounted) _openHub(CourseHubPage.course, key);
  }

  Widget _courseEntries(String? term, Widget child) => CourseHubEntries.wrap(
    widget.hub.courseHub,
    term,
    child,
    _openCourseEntry,
    ensureLoaded: widget.hub.onNeedCourseHub,
  );
}
