import 'package:test/test.dart';
import 'package:ubaa_app/domain.dart';

void main() {
  test('考试结束沿旧版严格大于结束时间，不根据状态或开始时间猜测', () {
    const exam = Exam(
      courseName: '合成考试',
      examDate: '2026-09-09 00:00:00',
      startTime: '08:00',
      endTime: '09:40',
      examStatus: 99,
    );
    expect(
      exam.isFinishedAt(DateTime(2026, 9, 9, 9, 40), arranged: true),
      isFalse,
    );
    expect(
      exam.isFinishedAt(DateTime(2026, 9, 9, 9, 40, 0, 0, 1), arranged: true),
      isTrue,
    );
    expect(
      exam.isFinishedAt(DateTime(2026, 9, 8, 23, 59), arranged: true),
      isFalse,
    );
    expect(exam.isFinishedAt(DateTime(2026, 9, 10), arranged: true), isTrue);
    const other = Exam(courseName: '未安排考试', examDate: '2020-01-01');
    expect(other.isFinishedAt(DateTime(2026), arranged: false), isFalse);
  });

  test('缺失和异常结束时间按旧23:59，非法日期不归一化而误隐藏', () {
    for (final end in <String?>[null, '待定', '24:00', '09:61']) {
      final exam = Exam(
        courseName: '合成考试',
        examDate: '2026-09-09',
        endTime: end,
      );
      expect(
        exam.isFinishedAt(DateTime(2026, 9, 9, 23, 59), arranged: true),
        isFalse,
      );
      expect(
        exam.isFinishedAt(DateTime(2026, 9, 9, 23, 59, 1), arranged: true),
        isTrue,
      );
    }
    for (final date in <String?>[
      null,
      '教务待确认',
      '2026-02-30',
      '2026-13-01',
      '2026-09-09T08:00:00',
    ]) {
      final exam = Exam(courseName: '合成考试', examDate: date);
      expect(exam.calendarDate, isNull);
      expect(exam.isFinishedAt(DateTime(2999), arranged: true), isFalse);
    }
    const precise = Exam(
      courseName: '合成考试',
      examDate: '2026-09-09',
      endTime: '09:40:30.123456',
    );
    expect(
      precise.isFinishedAt(
        DateTime(2026, 9, 9, 9, 40, 30, 123, 456),
        arranged: true,
      ),
      isFalse,
    );
    expect(
      precise.isFinishedAt(
        DateTime(2026, 9, 9, 9, 40, 30, 123, 457),
        arranged: true,
      ),
      isTrue,
    );
  });
}
