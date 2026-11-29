part of 'shell.dart';

extension UbaaShellFeaturePages on _UbaaMainShellState {
  Widget _buildFeaturePage(FeatureId feature) => FeatureReadNavigator(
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
    snapshot: widget.snapshots[feature]!,
    cacheEpoch: widget.readCacheEpoch,
    businessCacheEpoch: _contentEpoch,
    onExit: () => _changeNavigation(() => _openedFeature = null),
    onDepthChanged: (depth) {
      _readDepths[feature] = depth;
      _depthRevision.value++;
    },
    onRetry: () => widget.onRetryFeature(feature),
    onQuery: widget.onFeatureQuery == null
        ? null
        : (query) =>
              feature == FeatureId.cgyy &&
                  query.view == FeatureQueryView.cgyyLockCode
              ? Future<void>.value()
              : widget.onFeatureQuery!(feature, query),
    pageBuilder: (page) => PullToRefresh(
      onRefresh: () => _pull(() => _refreshFeature(feature)),
      enabled:
          _openedFeature == feature &&
          page.isCurrent &&
          widget.writeState.intent == null &&
          !(feature == FeatureId.cgyy &&
              page.query?.view == FeatureQueryView.cgyyLockCode),
      child: _courseEntries(
        page.query?.term,
        feature == FeatureId.bykc
            ? _buildBykcDetail(page)
            : feature == FeatureId.spoc || feature == FeatureId.judge
            ? _buildAssignmentDetail(page)
            : FeatureDetailView(
                key: page.pageKey,
                isLanding: page.isLanding,
                onOpenLockDisplay: widget.onOpenLockDisplay,
                onReadLockDisplay: widget.onReadLockDisplay,
                lockRefreshRevision: _lockRefreshRevision,
                visible: _openedFeature == feature && page.isCurrent,
                onLoadAllGrades: widget.onLoadAllGrades,
                writeBusy:
                    _directWriteActive != null || _bykcWriteActive != null,
                ygdkRecordsReadback: widget.ygdkRecordsReadback,
                reminderSettings: _effectiveReminder,
                reminderError: _reminderError,
                onReminderChanged: widget.onSaveYgdkReminder == null
                    ? null
                    : _setReminderEnabled,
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
                onLoadAcademicTerms: widget.onLoadAcademicTerms,
                onLoadExamTerms: widget.onLoadExamTerms,
                onLoadAcademicWeeks: widget.onLoadAcademicWeeks,
                scheduleImports: widget.scheduleImports,
                onSaveScheduleSemester: widget.onSaveScheduleSemester,
                onCancelScheduleImport: widget.onCancelScheduleImport,
                onLoadCgyyPurposes: widget.onLoadCgyyPurposes,
                onLoadCgyyDefaults: widget.onLoadCgyyDefaults,
                cgyyOnlyAvailable: _cgyyOnlyAvailable,
                onCgyyShowAll: () =>
                    _updateShell(() => _cgyyOnlyAvailable = false),
                onSaveCgyyDefaults: widget.onSaveCgyyDefaults,
                onScheduleTitle: page.onScheduleTitle,
                readCacheEpoch: _contentEpoch,
                onFetchSigninQr: widget.onFetchSigninQr,
                onSaveSigninQr: widget.onSaveSigninQr,
                onCheckSigninStatus: widget.onCheckSigninStatus,
                onCgyyCancelWrite:
                    !_hasWriteCommands ||
                        widget.onPrepareCgyyCancelWrite == null
                    ? null
                    : _startCgyyCancelWrite,
                onLibbookReserveWrite:
                    !_hasWriteCommands ||
                        widget.onPrepareLibbookReserveWrite == null
                    ? null
                    : _startLibbookReserveWrite,
                onLibbookCancelWrite:
                    !_hasWriteCommands ||
                        widget.onPrepareLibbookCancelWrite == null
                    ? null
                    : _startLibbookCancelWrite,
                onEvaluationWrite:
                    !_hasWriteCommands ||
                        widget.onPrepareEvaluationWrite == null
                    ? null
                    : _startEvaluation,
                onCgyySubmitWrite:
                    !_hasWriteCommands ||
                        widget.onPrepareCgyySubmitWrite == null
                    ? null
                    : _startCgyySubmitWrite,
                onYgdkSubmitWrite: !_hasYgdkSubmissionCapabilities
                    ? null
                    : _startYgdkSubmitWrite,
                onCaptureYgdkPhoto: _hasYgdkSubmissionCapabilities
                    ? widget.onCaptureYgdkPhoto
                    : null,
                onPickYgdkPhoto: _hasYgdkSubmissionCapabilities
                    ? widget.onPickYgdkPhoto
                    : null,
              ),
      ),
    ),
  );

  AssignmentDetailView _buildAssignmentDetail(FeatureReadPage page) {
    final spoc = page.snapshot.feature == FeatureId.spoc;
    final access = widget.assignmentAccess;
    return AssignmentDetailView.forPage(
      page,
      writeBusy: _directWriteActive != null || _bykcWriteActive != null,
      readCacheEpoch: _contentEpoch,
      access: spoc ? access : const AssignmentDetailAccess(),
      onSubmit: spoc && _hasWriteCommands && access.prepare != null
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
          filters: _bykcFilters,
          onFiltersChanged: (value) => unawaited(_saveBykcFilters(value)),
          filterError: _bykcFilterError,
          agenda: _bykcAgendaContext,
          write: !_hasWriteCommands || widget.onPrepareBykcWrite == null
              ? null
              : _startBykcWrite,
          sign: !_hasWriteCommands || widget.onPrepareBykcSignWrite == null
              ? null
              : _startBykcSignWrite,
        ),
      );
}
