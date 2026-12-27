import 'package:ubaa_bindings/ubaa_bindings.dart'
    show HealthCloudEvent, HealthCloudPage;

import '../store/read_result.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show HealthCloudEvent, HealthCloudPage, HealthCloudReport, HealthCloudYear;

enum HealthCloudGrade { missing, unknown, pass, fail }

extension HealthCloudEventStatus on HealthCloudEvent {
  HealthCloudGrade get status {
    if (result == null || grade?.contains('缺项') == true) {
      return HealthCloudGrade.missing;
    }
    if (grade == '不及格') return HealthCloudGrade.fail;
    if (grade == '及格' || grade == '良好' || grade == '优秀') {
      return HealthCloudGrade.pass;
    }
    final points = score;
    return points == null
        ? HealthCloudGrade.unknown
        : points < 60
        ? HealthCloudGrade.fail
        : HealthCloudGrade.pass;
  }
}

typedef ReadHealthCloud =
    Future<ReadResult<HealthCloudPage>> Function(String? year);
