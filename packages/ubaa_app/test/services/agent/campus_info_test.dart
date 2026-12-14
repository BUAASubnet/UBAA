import 'package:ubaa_app/src/services/agent/adapters/domain_reader.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

typedef _Scope = BridgeCampusInfoScope;

void main() {
  final now = DateTime(2026, 12, 12);
  late _Client client;
  late ResourceStore store;
  setUp(() {
    client = _Client();
    store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);
    addTearDown(client.dispose);
  });
  Future<BridgeCampusInfoPage> read(
    _Scope scope, {
    String? term,
    String? query,
  }) => DomainReader(store, client, () async => true, client.accountId).campus(
    BridgeCampusInfoRequest(scope: scope, term: term, query: query),
    null,
    false,
  );

  for (final (portal, cached, expected) in [
    ('计算机学院', '旧院系', '计算机学院'),
    ('', '软件学院', '软件学院'),
    (' ', null, ''),
  ]) {
    test('个人档案优先门户院系，保留已知校区：$expected', () async {
      store.portalIdentity.seed(
        PortalIdentity(identity: '学生', department: portal, fetchedAt: now),
        updatedAt: now,
      );
      store.campusProfile.seed(
        UserSummary(username: client.accountId, department: cached),
        updatedAt: now,
      );
      final page = await read(_Scope.profile);
      expect(page.profile!.department, expected);
      expect(
        page.profile!.campus,
        store.accountScopeSnapshot.effectiveCampus.label,
      );
      expect(page.partial, expected.isEmpty);
    });
  }
  test('未读邮件保留零值，校园卡失败不返回其他指标', () async {
    store.campusMetrics.seed(
      CampusMetrics(
        networkBalance: null,
        cardBalance: CampusMetricFailure('敏感错误', fetchedAt: now),
        unreadMail: CampusMetricValue(0, fetchedAt: now),
        borrowedBooks: null,
        cloudStorageRemaining: null,
      ),
      updatedAt: now,
    );
    final mail = await read(_Scope.unreadMailCount);
    expect(mail.unreadCount, 0);
    expect(mail.campusCard, isNull);
    await expectLater(read(_Scope.campusCard), throwsFormatException);
  });
  test('财务读取失败后保留缓存来源和零实发金额', () async {
    client.cachedFinance = FinanceSnapshot(
      entries: const [
        FinanceIncome(
          id: '不展示',
          description: '不展示',
          projectName: '奖学金',
          paidCents: 0,
        ),
      ],
      total: 1,
      route: ConnectionMode.direct,
      fetchedAt: now,
      fromCache: true,
      savedForOffline: true,
    );
    final page = await read(_Scope.finance);
    expect(client.financeReads, 1);
    expect(page.stale, isTrue);
    expect(page.finance!.single.category, '奖学金');
    expect(page.finance!.single.paid, 0);
  });
  test('体测按学校年份键读取，未列出的年份不发第二次请求', () async {
    final page = await read(_Scope.fitness, term: '2025');
    expect(client.yearRequest, '学校年份');
    expect(page.fitness!.first.term, '2025');
    expect(page.fitness!.first.item, '跳远');
    await expectLater(
      read(_Scope.fitness, term: '2024'),
      throwsFormatException,
    );
    expect(client.yearRequest, isNull);
  });
  test('校园指南直接检索公开事实，按校区过滤', () async {
    final page = await read(_Scope.campusGuide, query: '沙河图书馆插座');
    expect(page.campusGuide!.first.topic, '阅览区供电');
    final other = await read(_Scope.campusGuide, query: '学院路图书馆插座');
    expect(other.campusGuide!.any((hit) => hit.topic == '阅览区供电'), isFalse);
    expect(page.campusGuide!.every((hit) => hit.summary.isNotEmpty), isTrue);
  });
}

class _Client extends FakeBridgeSessionClient {
  int financeReads = 0;
  @override
  Future<FinanceSnapshot> fetchFinanceIncomes() async {
    financeReads++;
    throw const FormatException('在线读取失败');
  }

  String? yearRequest;
  @override
  Future<HealthCloudPage> fetchHealthCloudPage({String? year}) async {
    yearRequest = year;
    return HealthCloudPage(
      years: const [HealthCloudYear(2025, '学校年份')],
      selectedYear: year ?? '2026',
      report: const HealthCloudReport(
        heightCm: 180,
        events: [
          HealthCloudEvent('跳远', score: 75),
          HealthCloudEvent('长跑', score: 80),
        ],
      ),
      route: ConnectionMode.direct,
    );
  }
}
