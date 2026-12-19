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
  });
  final int courseCount;
  final double? totalCredits, gpa, weightedAverage, arithmeticAverage;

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

/// Core 对研究生成绩计算的独立加权统计。
final class GraduateGradeStatistics {
  const GraduateGradeStatistics({
    this.gpa,
    this.averageScore,
    required this.gpaCredits,
    required this.averageCredits,
  });
  final double? gpa, averageScore;
  final double gpaCredits, averageCredits;
}
