import 'package:test/test.dart';
import 'package:ubaa_app/domain.dart';

void main() {
  test('本科跨学期按累计绩点和学分合并，保留两位小数时中点取偶', () {
    for (final (points, expected) in [(19.0, 3.12), (21.0, 3.38)]) {
      final combined = GradeStatistics.combineUndergraduate([
        const GradeStatistics(
          courseCount: 1,
          totalCredits: 2,
          participatingCredits: 2,
          gpaPointsSum: 6,
        ),
        GradeStatistics(
          courseCount: 2,
          totalCredits: 6,
          participatingCredits: 6,
          gpaPointsSum: points,
        ),
      ]);
      expect(combined.gpa, expected);
    }
  });

  test('研究生离线跨学期统计保留独立分母，不使用本科分数换算', () {
    final terms = [
      for (final (code, stats) in [
        (
          'a',
          const GraduateGradeStatistics(
            gpa: 4,
            averageScore: 90,
            gpaCredits: 2,
            averageCredits: 4,
          ),
        ),
        (
          'b',
          const GraduateGradeStatistics(
            gpa: 2,
            averageScore: 60,
            gpaCredits: 6,
            averageCredits: 2,
          ),
        ),
      ])
        GradeTermRead(
          code: code,
          name: code,
          result: FeatureResult.success(
            overview: GradesTermOverview(
              requestTerm: code,
              termCode: code,
              grades: const [GradeRecord(score: '100', credit: 2)],
              statistics: stats,
            ),
          ),
        ),
    ];
    final value = GradesAggregate(terms: terms).statistics;
    expect(value.gpa, 2.5);
    expect(value.weightedAverage, 80);
    expect(value.arithmeticAverage, isNull);
  });
}
