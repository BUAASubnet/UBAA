part of 'domain_reader.dart';

extension GradeRead on DomainReader {
  Future<BridgeAcademicPage> grades(BridgeAcademicRequest request) async {
    final graduate = store.effectiveGraduate == true;
    final term = request.term;
    String? code;
    GraduateGradeStatistics? statistics;
    late Iterable<GradePresentation> courses;
    if (term != null && request.allTerms == true) _changed();
    if (!graduate && request.allTerms == true) {
      final index = await core(CoreSlotId.scheduleTerms, store.scheduleTerms);
      final all =
          await loadUndergraduateGradeTerms(
            store,
            index,
            forceRefresh: force,
            checkAccess: check,
          ) ??
          _changed();
      await check();
      partial |= !all.isComplete;
      for (final item in all.terms) {
        final key = GradesTermKey(item.code);
        evidence(item.result.evidence, key.staleTime);
        final slot = store.dynamicSlot<FeatureResult>(key);
        if (item.overview != null)
          stale |=
              slot.value.issue != null ||
              slot.isStale(store.currentTimestamp());
      }
      courses = all.courses;
    } else {
      if (!graduate && term != null) {
        final index = await core(CoreSlotId.scheduleTerms, store.scheduleTerms);
        code =
            gradeTermChoices(index)
                .where((entry) => entry.$1 == term || entry.$2 == term)
                .singleOrNull
                ?.$1 ??
            _changed();
      }
      final data = graduate
          ? await feature(const GradesOverviewKey())
          : code != null
          ? await feature(GradesTermKey(code))
          : await core(CoreSlotId.grades, store.grades);
      if (data.overview case GradesTermOverview info) {
        if (code != null && info.termCode != code) _changed();
        code = info.termCode;
        courses = info.grades;
        statistics = info.statistics;
      } else if (data.overview case GraduateGradesOverview info) {
        if (term == null) {
          courses = info.grades;
          statistics = info.statistics;
        } else {
          final selected =
              info.terms
                  .where((item) => item.code == term || item.name == term)
                  .singleOrNull ??
              _changed();
          code = selected.code;
          statistics = selected.statistics;
          courses = info.grades.where((grade) => grade.termCode == code);
        }
      } else {
        _changed();
      }
    }
    return _projectGrades(request, courses, code, statistics, graduate);
  }

  BridgeAcademicPage _projectGrades(
    BridgeAcademicRequest request,
    Iterable<GradePresentation> courses,
    String? code,
    GraduateGradeStatistics? statistics,
    bool graduate,
  ) {
    final query = request.query?.trim().toLowerCase() ?? '';
    if (query.isNotEmpty) {
      statistics = null;
      courses = courses.where(
        (grade) => [
          grade.courseName,
          grade.courseType,
        ].any((text) => text?.toLowerCase().contains(query) == true),
      );
    }
    final stats = statistics == null
        ? GradeStatistics.calculate(courses)
        : GradeStatistics.fromGraduate(statistics, courses);
    return BridgeAcademicPage(
      grades: [
        for (final grade in courses)
          BridgeGradeFact(
            term: grade.termCode ?? code,
            course: grade.courseName,
            credit: grade.credit,
            score: grade.score,
            gpa: grade.gradePoint,
          ),
      ],
      statistics: BridgeGradeTotals(
        term: code,
        courseCount: stats.courseCount,
        totalCredits: courses.every((grade) => grade.credit != null)
            ? stats.totalCredits
            : null,
        gpa: graduate ? statistics?.gpa : stats.gpa,
        weightedAverage: stats.weightedAverage,
        gpaCredits: statistics?.gpaCredits,
        averageCredits: statistics?.averageCredits,
      ),
      partial: partial,
      stale: stale,
    );
  }
}
