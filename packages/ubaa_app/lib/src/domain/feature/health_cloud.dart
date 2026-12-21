import 'package:ubaa_bindings/ubaa_bindings.dart'
    show HealthCloudEvent, HealthCloudReport, HealthCloudYear;

import '../common/route.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show HealthCloudEvent, HealthCloudReport, HealthCloudYear;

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

final class HealthCloudPage {
  const HealthCloudPage({
    required this.years,
    required this.selectedYear,
    required this.report,
    required this.route,
  });
  final List<HealthCloudYear> years;
  final String? selectedYear;
  final HealthCloudReport? report;
  final ConnectionMode route;
}

typedef ReadHealthCloud = Future<HealthCloudPage> Function(String? year);
