import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' show ValueDomain;

void main() {
  test('静音地址支持外域，规范化、去重、限量后只写入私密偏好', () async {
    final accounts = await savedAccounts();
    await accounts.saveMailMutedSenders([
      ' 发件人 < User+List@Example.ORG > ',
      'user+list@example.org',
      'a@b@c',
      '@host',
      'no-domain@',
      'a b@host',
      'bad',
      'a\u0000@host',
      for (var i = 0; i < 210; i++) 'n$i@example.test',
    ]);
    final muted = await accounts.readMailMutedSenders();
    expect(muted, hasLength(200));
    expect(muted.first, 'user+list@example.org');
    expect(muted.last, 'n198@example.test');
    expect(
      await accounts.listValues(ValueDomain.privatePreferences),
      contains('mail_muted_senders'),
    );
    expect(
      await accounts.listValues(ValueDomain.preferences),
      isNot(contains('mail_muted_senders')),
    );
    await accounts.dismissNotifPermission();
    expect(
      (await accounts.readOnboardingHints()).cloudSyncNudgeDismissed,
      isFalse,
    );
    await accounts.dismissCloudSyncNudge();
    final hints = await accounts.readOnboardingHints();
    expect(
      hints.notifPermissionDismissed && hints.cloudSyncNudgeDismissed,
      isTrue,
    );
    await accounts.activate('other', 'pw');
    expect(await accounts.readMailMutedSenders(), isEmpty);
    expect(
      (await accounts.readOnboardingHints()).notifPermissionDismissed,
      isFalse,
    );
  });

  test('账号偏好分域存取，普通退出保留且切换账号隔离', () async {
    final accounts = await savedAccounts();
    final a = accounts.activeAccount!;
    final filters = BykcCourseFilters(
      categories: ['美育'],
      hideAgendaConflicts: true,
    );
    final changes = <ValueDomain>[];
    accounts.onValueChanged = changes.add;
    await accounts.saveBykcFilters(filters);
    await accounts.saveReminder(
      const YgdkReminderSettings(
        enabled: false,
        manualEnabled: false,
        weekDoneKey: 'week',
      ),
    );
    expect(changes, [ValueDomain.preferences, ValueDomain.preferences]);
    await accounts.writeCalendar(
      const SystemCalendarSyncSettings(enabled: true, calendarId: 'demo'),
    );
    await accounts.saveRecentFeatures([
      FeatureId.schedule,
      FeatureId.schedule,
      FeatureId.grades,
    ]);
    await accounts.writeValue('campus_preference', 'hangzhou');
    await accounts.saveCgyy(const CgyyReservationDefaults(phone: 'synthetic'));
    expect(
      await accounts.listValues(ValueDomain.preferences),
      isNot(contains('cgyy_defaults')),
    );
    expect(
      await accounts.listValues(ValueDomain.privatePreferences),
      contains('cgyy_defaults'),
    );
    expect(
      await accounts.listValues(ValueDomain.localOnly),
      contains('system_calendar'),
    );
    await accounts.signOut();
    await accounts.activate('other', 'pw');
    expect(await accounts.readBykcFilters(), isNull);
    expect((await accounts.readReminder()).enabled, isTrue);
    expect(await accounts.readCgyy(), isNull);
    expect(await accounts.readRecentFeatures(), isEmpty);
    await accounts.activate(a.username, 'pw');
    expect((await accounts.readCgyy())?.phone, 'synthetic');
    expect((await accounts.readReminder()).weekDoneKey, 'week');
    expect((await accounts.readCalendar()).calendarId, 'demo');
    expect(await accounts.readRecentFeatures(), [
      FeatureId.schedule,
      FeatureId.grades,
    ]);
    expect(await accounts.readBykcFilters(), filters);
    expect(await accounts.readValue('campus_preference'), 'hangzhou');
    await accounts.saveBykcFilters(BykcCourseFilters());
    expect(await accounts.readBykcFilters(), isNull);
  });
}
