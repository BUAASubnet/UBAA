import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/src/features/grades/detail_view.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('生产宿主将成绩聚合读取能力接到成绩专属页', (tester) async {
    const term = '2026-2027-1';
    final client = FakeBridgeSessionClient(accountId: 'fixture')
      ..remoteCoreData[CoreSlotId.grades] = const FeatureResult.success(
        resolvedRoute: ConnectionMode.webvpn,
        overview: GraduateGradesOverview(
          grades: const [
            GradePresentation(
              courseName: '合成课程',
              courseCode: 'fixture-course',
              termCode: term,
              score: '90',
            ),
          ],
          terms: const [
            GraduateGradeTerm(
              code: term,
              name: '合成学期',
              statistics: GraduateGradeStatistics(
                gpa: 4.0,
                averageScore: 90,
                gpaCredits: 3,
                averageCredits: 3,
              ),
            ),
          ],
          statistics: const GraduateGradeStatistics(
            gpa: 4.0,
            averageScore: 90,
            gpaCredits: 3,
            averageCredits: 3,
          ),
        ),
      );
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'fixture',
            username: 'fixture',
          ),
        ),
        preferenceValues: acceptedPrivacyPreferences(),
        credentialVault: MemoryCredentialVault(),
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.grades);

    final page = tester.widget<GradesDetailView>(find.byType(GradesDetailView));
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final access = page.access;
    expect(access, same(shell.details.gradesAccess));
    expect(access.loadAllGrades, isNotNull, reason: 'loadAllGrades');
    final aggregate = await access.loadAllGrades!(true, (_) {});
    expect(aggregate.terms.single.code, term);
    expect(aggregate.terms.single.result.details.single.title, '合成课程');
  });
}
