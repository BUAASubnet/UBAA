import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show GradeStatistics, UndergraduateGradeStatistics;

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show UndergraduateGradeStatistics;

/// Core 对研究生成绩计算的独立加权统计。
typedef GraduateGradeStatistics = rust.GradeStatistics;

final class GradeRecord {
  const GradeRecord({
    this.courseName,
    this.courseCode,
    this.score,
    this.gradePoint,
    this.credit,
    this.courseType,
    this.scoreType,
    this.termCode,
  });

  final String? courseName;
  final String? courseCode;
  final String? score;
  final String? gradePoint;
  final double? credit;
  final String? courseType;
  final String? scoreType;
  final String? termCode;
}

final class GradeStatistics {
  const GradeStatistics({
    required this.courseCount,
    required this.totalCredits,
    this.gpa,
    this.weightedAverage,
    this.arithmeticAverage,
    this.participatingCredits = 0,
    this.gpaPointsSum = 0,
    this.weightedScoreSum = 0,
    this.arithmeticScoreSum = 0,
    this.scoredCourseCount = 0,
  });
  final int courseCount;
  final double? totalCredits, gpa, weightedAverage, arithmeticAverage;

  /// Core 下发的无舍入累计量，供跨学期无损聚合。
  final double participatingCredits;
  final double gpaPointsSum;
  final double weightedScoreSum;
  final double arithmeticScoreSum;
  final int scoredCourseCount;

  factory GradeStatistics.fromUndergraduate(
    rust.UndergraduateGradeStatistics stats,
  ) => GradeStatistics(
    courseCount: stats.courseCount,
    totalCredits: stats.totalCredits,
    gpa: stats.gpa,
    weightedAverage: stats.weightedAverage,
    arithmeticAverage: stats.arithmeticAverage,
    participatingCredits: stats.participatingCredits,
    gpaPointsSum: stats.gpaPointsSum,
    weightedScoreSum: stats.weightedScoreSum,
    arithmeticScoreSum: stats.arithmeticScoreSum,
    scoredCourseCount: stats.scoredCourseCount,
  );

  static GradeStatistics combineUndergraduate(Iterable<GradeStatistics> terms) {
    var courseCount = 0;
    var hasCredits = false;
    var totalCredits = 0.0;
    var participatingCredits = 0.0;
    var gpaPointsSum = 0.0;
    var weightedScoreSum = 0.0;
    var arithmeticScoreSum = 0.0;
    var scoredCourseCount = 0;
    for (final term in terms) {
      courseCount += term.courseCount;
      if (term.totalCredits case final credits?) {
        hasCredits = true;
        totalCredits += credits;
      }
      participatingCredits += term.participatingCredits;
      gpaPointsSum += term.gpaPointsSum;
      weightedScoreSum += term.weightedScoreSum;
      arithmeticScoreSum += term.arithmeticScoreSum;
      scoredCourseCount += term.scoredCourseCount;
    }
    return GradeStatistics(
      courseCount: courseCount,
      totalCredits: hasCredits ? _roundTiesEven2(totalCredits) : null,
      gpa: participatingCredits > 0
          ? _roundTiesEven2(gpaPointsSum / participatingCredits)
          : null,
      weightedAverage: participatingCredits > 0
          ? _roundTiesEven2(weightedScoreSum / participatingCredits)
          : null,
      arithmeticAverage: scoredCourseCount > 0
          ? _roundTiesEven2(arithmeticScoreSum / scoredCourseCount)
          : null,
      participatingCredits: participatingCredits,
      gpaPointsSum: gpaPointsSum,
      weightedScoreSum: weightedScoreSum,
      arithmeticScoreSum: arithmeticScoreSum,
      scoredCourseCount: scoredCourseCount,
    );
  }

  factory GradeStatistics.fromGraduate(
    GraduateGradeStatistics stats,
    Iterable<GradeRecord> grades,
  ) => GradeStatistics(
    courseCount: grades.length,
    totalCredits: grades.fold<double>(0, (sum, g) => sum + (g.credit ?? 0)),
    gpa: stats.gpa,
    weightedAverage: stats.averageScore,
  );

  factory GradeStatistics.credits(Iterable<GradeRecord> grades) =>
      GradeStatistics(
        courseCount: grades.length,
        totalCredits: grades.fold<double>(
          0,
          (sum, grade) => sum + (grade.credit ?? 0),
        ),
      );
}

double _roundTiesEven2(double value) {
  if (!value.isFinite) return value;
  final scaled = value * 100.0;
  final floor = scaled.floorToDouble();
  final diff = scaled - floor;
  final rounded = diff > 0.5
      ? floor + 1.0
      : diff < 0.5
      ? floor
      : floor.remainder(2.0) == 0.0
      ? floor
      : floor + 1.0;
  final out = rounded / 100.0;
  return out == 0.0 ? 0.0 : out;
}
