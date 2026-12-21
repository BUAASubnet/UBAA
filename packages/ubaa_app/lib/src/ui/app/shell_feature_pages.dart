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
      cacheEpoch: (_host.readCacheEpoch, _host.featureMutations[feature]),
      businessCacheEpoch: _contentEpoch,
      onExit: () => _changeNavigation(() => _openedFeature = null),
      onDepthChanged: (depth) {
        _readDepths[feature] = depth;
        _depthRevision.value++;
      },
      onRetry: () =>
          _joinRefresh((feature, 'retry'), () => _host.retryFeature(feature)),
      onQuery: _host.queryFeature == null
          ? null
          : (query) =>
                feature == FeatureId.cgyy &&
                    query.view == FeatureQueryView.cgyyLockCode
                ? Future<void>.value()
                : _host.queryFeature!(feature, query),
      pageBuilder: (page) => PullToRefresh(
        onRefresh: () =>
            _pull(() => _refreshFeature(feature, currentQueryOnly: true)),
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
    final listenable = _host.snapshotListenables[feature];
    if (listenable != null) {
      return ValueListenableBuilder<FeatureSnapshot>(
        valueListenable: listenable,
        builder: (_, snapshot, _) => buildNavigator(snapshot),
      );
    }
    return buildNavigator(_host.snapshots[feature]!);
  }

  Widget _buildFeaturePageBody(FeatureId feature, FeatureReadPage page) =>
      switch (feature) {
        FeatureId.bykc => _buildBykcDetail(page),
        FeatureId.spoc || FeatureId.judge => _buildAssignmentDetail(page),
        FeatureId.schedule => ScheduleDetailView.forPage(
          page,
          visible: _openedFeature == feature && page.isCurrent,
          readCacheEpoch: _contentEpoch,
          loadTerms: _host.loadScheduleTerms,
          loadWeeks: _host.loadScheduleWeeks,
          imports: _host.scheduleImports,
          onSave: _host.saveScheduleImport,
          onCancelImport: _host.cancelScheduleImport,
        ),
        FeatureId.libbook => LibbookDetailView.forPage(
          page,
          onReserve: _hasWriteCommands && _host.libbookReserve != null
              ? _startLibbookReserveWrite
              : null,
          onCancel: _hasWriteCommands && _host.libbookCancel != null
              ? _startLibbookCancelWrite
              : null,
          writeBusy: _directWriteActive != null || _bykcWriteActive != null,
          readCacheEpoch: _contentEpoch,
        ),
        FeatureId.ygdk => _buildYgdkDetail(page),
        FeatureId.cgyy || FeatureId.hangzhouCgyy => _buildCgyyDetail(page),
        FeatureId.exam => ExamDetailView.forPage(
          page,
          visible: _openedFeature == feature && page.isCurrent,
          readCacheEpoch: _contentEpoch,
          loadTerms: _host.loadExamTerms,
        ),
        FeatureId.grades => GradesDetailView.forPage(
          page,
          visible: _openedFeature == feature && page.isCurrent,
          readCacheEpoch: _contentEpoch,
          loadAllGrades: _host.loadAllGrades,
        ),
        FeatureId.evaluation => EvaluationDetailView.forPage(
          page,
          visible: _openedFeature == feature && page.isCurrent,
          readCacheEpoch: _contentEpoch,
          onSubmit: _hasWriteCommands ? _startEvaluation : null,
          writeBusy: _writeBusy,
        ),
        FeatureId.signin => SigninDetailView.forPage(
          page,
          signin: _host.signin,
          visible: _openedFeature == feature && page.isCurrent,
          readCacheEpoch: _contentEpoch,
        ),
        FeatureId.classroom => FeatureDetailView(
          key: page.pageKey,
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
        reminder: (
          settings: _effectiveReminder,
          error: _reminderError,
          onChanged: _host.saveYgdkReminder == null
              ? null
              : _setReminderEnabled,
        ),
        writeBusy: _directWriteActive != null || _bykcWriteActive != null,
        readCacheEpoch: _contentEpoch,
        onSubmit: _hasYgdkSubmissionCapabilities ? _startYgdkSubmitWrite : null,
        onPickPhoto: _host.ygdkPickPhoto,
        onCapturePhoto: _host.ygdkCapturePhoto,
      );

  CgyyDetailView _buildCgyyDetail(FeatureReadPage page) =>
      CgyyDetailView.forPage(
        page,
        visible: _openedFeature == page.snapshot.feature && page.isCurrent,
        hangzhou: page.snapshot.feature == FeatureId.hangzhouCgyy
            ? _hangzhouCgyyWrite
            : null,
        openLockDisplay: _host.cgyyOpenLockDisplay,
        readLockDisplay: _host.cgyyReadLockDisplay,
        loadPurposes: _host.cgyyLoadPurposes,
        loadDefaults: _host.cgyyLoadDefaults,
        saveDefaults: _host.cgyySaveDefaults,
        presentation: (
          lockRefreshRevision: _lockRefreshRevision,
          onlyAvailable: _cgyyOnlyAvailable,
          onShowAll: () => _updateShell(() => _cgyyOnlyAvailable = false),
        ),
        writeBusy: _directWriteActive != null || _bykcWriteActive != null,
        readCacheEpoch: _contentEpoch,
        onCancel: _hasWriteCommands && _host.cgyyCancel != null
            ? _startCgyyCancelWrite
            : null,
        onSubmit: _hasWriteCommands && _host.cgyySubmit != null
            ? _startCgyySubmitWrite
            : null,
      );

  AssignmentDetailView _buildAssignmentDetail(FeatureReadPage page) {
    final spoc = page.snapshot.feature == FeatureId.spoc;
    return AssignmentDetailView.forPage(
      page,
      writeBusy: _directWriteActive != null || _bykcWriteActive != null,
      readCacheEpoch: _contentEpoch,
      files: spoc ? _host.spocFiles : null,
      pickFile: spoc ? _host.pickSpocFile : null,
      onSubmit: spoc && _hasWriteCommands && _host.spocSubmit != null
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
        chosenDetail: page.bykc.chosenDetail,
        listCourse: page.bykc.listCourse,
        pendingCourseId: _bykcWriteActive?.$2,
        openChosen: page.bykc.openChosen,
        filters: _bykcPrefs.value,
        onFiltersChanged: (value) => unawaited(_saveBykcFilters(value)),
        filterError: _bykcPrefs.error,
        agenda: _bykcAgendaContext,
        onWrite: !_hasWriteCommands || _host.bykcCourseAction == null
            ? null
            : _startBykcWrite,
        onSign: !_hasWriteCommands || _host.bykcSign == null
            ? null
            : _startBykcSignWrite,
      );
}
