part of 'shell.dart';

extension UbaaShellFeaturePages on _UbaaMainShellState {
  Widget _buildFeaturePage(FeatureId feature) {
    Widget buildNavigator(FeatureSnapshot snapshot) => FeatureReadNavigator(
      key: _readPageKeys.putIfAbsent(
        feature,
        () => GlobalKey<FeatureReadNavigatorState>(),
      ),
      initialHomeTarget: _pendingHomeTarget?.feature == feature
          ? _pendingHomeTarget
          : null,
      onVisibleSnapshot: (snapshot, title) {
        if (_openedFeature == feature &&
            _visiblePage.value != (snapshot, title)) {
          _visiblePage.value = (snapshot, title);
        }
      },
      snapshot: snapshot,
      cacheEpoch: widget.cache.readCacheEpoch,
      businessCacheEpoch: _contentEpoch,
      onExit: () {
        widget.reads.onFeatureExit?.call(feature);
        _changeNavigation(() => _openedFeature = null);
      },
      onReturnToLanding: (reload) =>
          widget.reads.onFeatureReturnToLanding?.call(feature, reload: reload),
      onDepthChanged: (depth) {
        _readDepths[feature] = depth;
        _depthRevision.value++;
      },
      onRetry: () => widget.reads.onRetryFeature(feature),
      onQuery: widget.reads.onFeatureQuery == null
          ? null
          : (query) =>
                feature == FeatureId.cgyy &&
                    query.view == FeatureQueryView.cgyyLockCode
                ? Future<void>.value()
                : widget.reads.onFeatureQuery!(feature, query),
      pageBuilder: (page) => PullToRefresh(
        onRefresh: () => _pull(() => _refreshFeature(feature)),
        enabled:
            _openedFeature == feature &&
            page.isCurrent &&
            !_writeBusy &&
            !(feature == FeatureId.cgyy &&
                page.query?.view == FeatureQueryView.cgyyLockCode),
        child: _courseEntries(
          page.query?.term,
          _buildFeaturePageBody(feature, page),
        ),
      ),
    );
    final listenable = widget.reads.snapshotListenables[feature];
    if (listenable != null) {
      return ValueListenableBuilder<FeatureSnapshot>(
        valueListenable: listenable,
        builder: (_, snapshot, _) => buildNavigator(snapshot),
      );
    }
    return buildNavigator(widget.reads.snapshots[feature]!);
  }

  Widget _buildFeaturePageBody(FeatureId feature, FeatureReadPage page) =>
      switch (feature) {
        FeatureId.bykc => _buildBykcDetail(page),
        FeatureId.spoc || FeatureId.judge => _buildAssignmentDetail(page),
        FeatureId.schedule => ScheduleDetailView.forPage(
          page,
          access: widget.details.scheduleAccess,
          visible: _openedFeature == feature && page.isCurrent,
          readCacheEpoch: _contentEpoch,
        ),
        FeatureId.libbook => LibbookDetailView.forPage(
          page,
          access: widget.loans.libbookAccess,
          onReserve: _hasWriteCommands ? _startLibbookReserveWrite : null,
          onCancel: _hasWriteCommands ? _startLibbookCancelWrite : null,
          writeBusy: _directWriteActive != null || _bykcWriteActive != null,
          readCacheEpoch: _contentEpoch,
        ),
        FeatureId.ygdk => _buildYgdkDetail(page),
        FeatureId.cgyy || FeatureId.hangzhouCgyy => _buildCgyyDetail(page),
        FeatureId.exam => ExamDetailView.forPage(
          page,
          access: widget.details.examAccess,
          visible: _openedFeature == feature && page.isCurrent,
          readCacheEpoch: _contentEpoch,
        ),
        FeatureId.grades => GradesDetailView.forPage(
          page,
          access: widget.details.gradesAccess,
          visible: _openedFeature == feature && page.isCurrent,
          readCacheEpoch: _contentEpoch,
        ),
        FeatureId.evaluation => EvaluationDetailView.forPage(
          page,
          access: widget.details.evaluationAccess,
          visible: _openedFeature == feature && page.isCurrent,
          readCacheEpoch: _contentEpoch,
          onSubmit: _hasWriteCommands ? _startEvaluation : null,
        ),
        FeatureId.signin => SigninDetailView.forPage(
          page,
          access: widget.details.signinAccess,
          visible: _openedFeature == feature && page.isCurrent,
          readCacheEpoch: _contentEpoch,
        ),
        FeatureId.classroom => FeatureDetailView(
          key: page.pageKey,
          isLanding: page.isLanding,
          visible: _openedFeature == feature && page.isCurrent,
          writeBusy: _directWriteActive != null || _bykcWriteActive != null,
          feature: feature,
          snapshot: page.snapshot,
          paginationGeneration: page.paging.generation,
          loadingMore: page.paging.loading,
          moreError: page.paging.error,
          hasMore: page.paging.hasMore,
          onLoadMore: page.paging.onLoadMore,
          query: page.query,
          backLabel: page.backLabel,
          onBack: page.onBack,
          onRetry: page.onRetry,
          onQuery: page.onQuery,
          onNavigate: page.onNavigate,
          onSwitchView: page.onSwitchView,
          readCacheEpoch: _contentEpoch,
        ),
      };

  YgdkDetailView _buildYgdkDetail(FeatureReadPage page) =>
      YgdkDetailView.forPage(
        page,
        access: widget.details.ygdkAccess,
        reminder: (
          settings: _effectiveReminder,
          error: _reminderError,
          onChanged: widget.details.ygdkAccess.saveReminder == null
              ? null
              : _setReminderEnabled,
        ),
        writeBusy: _directWriteActive != null || _bykcWriteActive != null,
        readCacheEpoch: _contentEpoch,
        onSubmit: _hasYgdkSubmissionCapabilities ? _startYgdkSubmitWrite : null,
      );

  CgyyDetailView _buildCgyyDetail(FeatureReadPage page) =>
      CgyyDetailView.forPage(
        page,
        visible: _openedFeature == page.snapshot.feature && page.isCurrent,
        hangzhou: page.snapshot.feature == FeatureId.hangzhouCgyy
            ? _hangzhouCgyyWrite
            : null,
        access: widget.details.cgyyAccess,
        presentation: (
          lockRefreshRevision: _lockRefreshRevision,
          onlyAvailable: _cgyyOnlyAvailable,
          onShowAll: () => _updateShell(() => _cgyyOnlyAvailable = false),
        ),
        writeBusy: _directWriteActive != null || _bykcWriteActive != null,
        readCacheEpoch: _contentEpoch,
        onCancel: _hasWriteCommands ? _startCgyyCancelWrite : null,
        onSubmit: _hasWriteCommands ? _startCgyySubmitWrite : null,
      );

  AssignmentDetailView _buildAssignmentDetail(FeatureReadPage page) {
    final spoc = page.snapshot.feature == FeatureId.spoc;
    final access = widget.details.assignmentAccess;
    return AssignmentDetailView.forPage(
      page,
      writeBusy: _directWriteActive != null || _bykcWriteActive != null,
      readCacheEpoch: _contentEpoch,
      access: spoc ? access : const AssignmentDetailAccess(),
      onSubmit: spoc && _hasWriteCommands && access.submit != null
          ? _startSpocSubmitWrite
          : null,
    );
  }

  BykcDetailView _buildBykcDetail(FeatureReadPage page) =>
      BykcDetailView.forPage(
        page,
        visible: _openedFeature == FeatureId.bykc && page.isCurrent,
        readCacheEpoch: _contentEpoch,
        writeBusy: _directWriteActive != null,
        access: BykcDetailAccess(
          chosenDetail: page.bykc.chosenDetail,
          listCourse: page.bykc.listCourse,
          pendingCourseId: _bykcWriteActive?.$2,
          openChosen: page.bykc.openChosen,
          filters: _bykcPrefs.value,
          onFiltersChanged: (value) => unawaited(_saveBykcFilters(value)),
          filterError: _bykcPrefs.error,
          agenda: _bykcAgendaContext,
          write: !_hasWriteCommands || widget.details.onBykcCourseAction == null
              ? null
              : _startBykcWrite,
          sign: !_hasWriteCommands || widget.details.onBykcSign == null
              ? null
              : _startBykcSignWrite,
        ),
      );
}
