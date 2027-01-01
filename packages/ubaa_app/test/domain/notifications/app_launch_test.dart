import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';

void main() {
  const owner = '0123456789abcdef0123456789abcdef';

  test(
    '同时支持 ubaa://widget/open 与 ubaa://open，并严格校验 owner/generation/forceRefresh',
    () {
      final widgetUri = widgetLink(
        owner,
        'schedule',
        scheduleWeek: (term: '20261', number: 5),
      );
      final parsedWidget = parseAppLaunch(widgetUri, owner: owner);
      expect(parsedWidget, isA<ScheduleAppLaunch>());
      expect(parsedWidget!.isWidgetLink, isTrue);
      expect(parsedWidget.forceRefresh, isFalse);
      expect(parsedWidget.generation, isNull);

      final openUri = appLaunchLink(
        owner,
        'schedule',
        generation: 12,
        forceRefresh: true,
        scheduleWeek: (term: '20261', number: 5),
      );
      expect(openUri.startsWith('ubaa://open?'), isTrue);
      final parsedOpen = parseAppLaunch(openUri, owner: owner);
      expect(parsedOpen, isA<ScheduleAppLaunch>());
      final schedule = parsedOpen! as ScheduleAppLaunch;
      expect(schedule.isWidgetLink, isFalse);
      expect(schedule.generation, 12);
      expect(schedule.forceRefresh, isTrue);
      expect(schedule.navigation?.term, '20261');
      expect(schedule.navigation?.week, 5);

      // 跨账号严格拒绝。
      expect(parseAppLaunch(openUri, owner: 'other-account'), isNull);
      // 非法 generation 或 forceRefresh 严格拒绝。
      expect(
        parseAppLaunch(
          'ubaa://open?owner=$owner&target=home&generation=-1',
          owner: owner,
        ),
        isNull,
      );
      expect(
        parseAppLaunch(
          'ubaa://open?owner=$owner&target=home&generation=abc',
          owner: owner,
        ),
        isNull,
      );
      expect(
        parseAppLaunch(
          'ubaa://open?owner=$owner&target=home&forceRefresh=yes',
          owner: owner,
        ),
        isNull,
      );
    },
  );

  test('通用深链支持全部 FeatureId 与 ShellUtility 及邮箱 openUid', () {
    for (final feature in FeatureId.values) {
      final link = appLaunchLink(
        owner,
        'feature',
        generation: 3,
        forceRefresh: true,
        navigation: OpenFeatureRootTarget(feature: feature),
      );
      final parsed = parseAppLaunch(link, owner: owner);
      expect(parsed, isA<FeatureAppLaunch>(), reason: feature.name);
      final target = parsed! as FeatureAppLaunch;
      expect(target.feature, feature);
      expect(target.generation, 3);
      expect(target.forceRefresh, isTrue);
    }

    // 杭州研讨室订单页。
    final hzLink = appLaunchLink(
      owner,
      'feature',
      navigation: const OpenCgyyOrdersTarget(feature: FeatureId.hangzhouCgyy),
    );
    final hzParsed = parseAppLaunch(hzLink, owner: owner) as FeatureAppLaunch?;
    expect(hzParsed, isNotNull);
    expect(hzParsed!.feature, FeatureId.hangzhouCgyy);
    expect(hzParsed.navigation, isA<OpenCgyyOrdersTarget>());

    // 图书馆座位“我的预约”直达目标。
    final libbookLink = appLaunchLink(
      owner,
      'feature',
      navigation: const OpenLibbookBookingsTarget(),
    );
    final libbookParsed =
        parseAppLaunch(libbookLink, owner: owner) as FeatureAppLaunch?;
    expect(libbookParsed, isNotNull);
    expect(libbookParsed!.feature, FeatureId.libbook);
    expect(libbookParsed.navigation, isA<OpenLibbookBookingsTarget>());

    // 邮箱 + openUid + forceRefresh。
    final mailLink = appLaunchLink(
      owner,
      'utility',
      utility: AppLaunchUtility.mail,
      openUid: '98765',
      forceRefresh: true,
      generation: 7,
    );
    final parsedMail = parseAppLaunch(mailLink, owner: owner);
    expect(parsedMail, isA<UtilityAppLaunch>());
    final mail = parsedMail! as UtilityAppLaunch;
    expect(mail.utility, AppLaunchUtility.mail);
    expect(mail.openUid, '98765');
    expect(mail.forceRefresh, isTrue);
    expect(mail.generation, 7);

    // 支持 camelCase 与 snake_case 工具名（libraryLoans / library_loans）。
    for (final raw in ['dormitory', 'libraryLoans', 'library_loans']) {
      final parsed = parseAppLaunch(
        'ubaa://open?owner=$owner&target=utility&utility=$raw&forceRefresh=true',
        owner: owner,
      );
      expect(parsed, isA<UtilityAppLaunch>(), reason: raw);
    }

    // 非邮箱工具不允许携带 openUid。
    expect(
      parseAppLaunch(
        'ubaa://open?owner=$owner&target=utility&utility=dormitory&openUid=12',
        owner: owner,
      ),
      isNull,
    );
  });

  test('严格解析 Rust delivery.rs 生成的全部后台通知深链格式（P0-4 回归）', () {
    // 单封新邮件通知（含 openUid=42）。
    final singleMail = parseAppLaunch(
      'ubaa://open?target=utility&utility=mail&owner=$owner&generation=1&forceRefresh=true&openUid=42',
      owner: owner,
    );
    expect(singleMail, isA<UtilityAppLaunch>());
    final mailTarget = singleMail! as UtilityAppLaunch;
    expect(mailTarget.utility, AppLaunchUtility.mail);
    expect(mailTarget.generation, 1);
    expect(mailTarget.forceRefresh, isTrue);
    expect(mailTarget.openUid, '42');
    expect(mailTarget.isWidgetLink, isFalse);

    // 邮件汇总 / 邮箱重绑通知（无 openUid）。
    final mailSummary = parseAppLaunch(
      'ubaa://open?target=utility&utility=mail&owner=$owner&generation=1&forceRefresh=true',
      owner: owner,
    );
    expect(mailSummary, isA<UtilityAppLaunch>());
    final summaryTarget = mailSummary! as UtilityAppLaunch;
    expect(summaryTarget.utility, AppLaunchUtility.mail);
    expect(summaryTarget.generation, 1);
    expect(summaryTarget.forceRefresh, isTrue);
    expect(summaryTarget.openUid, isNull);

    // 宿舍低电量 / 电表过期通知。
    final dorm = parseAppLaunch(
      'ubaa://open?target=utility&utility=dormitory&owner=$owner&generation=1&forceRefresh=true',
      owner: owner,
    );
    expect(dorm, isA<UtilityAppLaunch>());
    final dormTarget = dorm! as UtilityAppLaunch;
    expect(dormTarget.utility, AppLaunchUtility.dormitory);
    expect(dormTarget.generation, 1);
    expect(dormTarget.forceRefresh, isTrue);
    expect(dormTarget.openUid, isNull);
  });
}
