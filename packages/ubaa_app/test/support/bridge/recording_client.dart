import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'recording_reads.dart';

export 'fixture_route.dart' show fixtureWebVpnRoute;

class FixtureSetterRecordingBackend extends BridgeBackend {
  FixtureSetterRecordingBackend(super.client, this.events);

  final List<String> events;

  @override
  Future<BackendRouteSettings> setDefaultRoutePolicy(RoutePolicy policy) {
    events.add('backend.set:${policy.name}');
    return super.setDefaultRoutePolicy(policy);
  }
}

class FixtureCharacterizationBridgeClient implements BridgeClient {
  FixtureCharacterizationBridgeClient({
    this.emptyReads = false,
    this.ygdkOverviewFixture,
    List<String>? events,
  }) : calls = events ?? <String>[];

  final bool emptyReads;
  final BridgeYgdkOverview? ygdkOverviewFixture;
  late final _reads = FixtureReadResponses(emptyReads, ygdkOverviewFixture);
  final List<String> calls;
  final Map<Symbol, Object> writeRequests = <Symbol, Object>{};
  BridgeError? authError;
  BridgeError? discardError;
  BridgeLoginOutcome loginOutcome = _readyLoginOutcome;
  BridgeWriteCommitResult commitResult = const BridgeWriteCommitResult(
    operation: BridgeWriteOperation.bykcSelectCourse,
    success: true,
    message: '已提交',
    outcomeUnknown: false,
    resolvedRoute: BridgeConnectionMode.webVpn,
  );

  @override
  int contractVersion() => 54;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final member = invocation.memberName;
    if (_readMembers.contains(member)) {
      calls.add(fixtureDescribeReadCall(invocation));
      return _reads.read(invocation);
    }
    if (_writeMembers.containsKey(member)) {
      calls.add(_symbolName(member));
      writeRequests[member] = invocation.namedArguments[#request] as Object;
      return Future<BridgeWriteIntent>.value(
        _bridgeIntent(_writeMembers[member]!),
      );
    }
    switch (member) {
      case #setDefaultRoutePolicy:
        final policy = invocation.namedArguments[#policy] as BridgeRoutePolicy;
        calls.add('client.set:${policy.name}');
        return Future<BridgeRouteSettings>.value(
          BridgeRouteSettings(
            defaultPolicy: policy,
            activeRoutes: const <BridgeConnectionMode>[
              BridgeConnectionMode.direct,
              BridgeConnectionMode.webVpn,
            ],
          ),
        );
      case #prepareLogin:
        calls.add('client.prepareLogin');
        return Future<BridgeLoginPreparation>.value(
          const BridgeLoginPreparation(routes: <BridgeRouteLoginResult>[]),
        );
      case #login:
        calls.add(
          'client.login:${invocation.namedArguments[#username] as String}',
        );
        return Future<BridgeLoginOutcome>.value(loginOutcome);
      case #routeSettings:
        calls.add('client.routeSettings');
        return Future<BridgeRouteSettings>.value(
          const BridgeRouteSettings(
            defaultPolicy: BridgeRoutePolicy.auto,
            activeRoutes: <BridgeConnectionMode>[
              BridgeConnectionMode.direct,
              BridgeConnectionMode.webVpn,
            ],
          ),
        );
      case #authStatus:
        calls.add('client.authStatus');
        final error = authError;
        authError = null;
        if (error != null) return Future<BridgeLoginOutcome>.error(error);
        return Future<BridgeLoginOutcome>.value(_readyLoginOutcome);
      case #logout:
        calls.add('client.logout');
        return Future<void>.value();
      case #dispose:
        calls.add('client.dispose');
        return Future<void>.value();
      case #commitWrite:
        calls.add(
          'commitWrite:intentId=${invocation.namedArguments[#intentId]}',
        );
        return Future<BridgeWriteCommitResult>.value(commitResult);
      case #discardWriteIntent:
        calls.add(
          'discardWriteIntent:intentId=${invocation.namedArguments[#intentId]}',
        );
        final error = discardError;
        discardError = null;
        if (error != null) return Future<void>.error(error);
        return Future<void>.value();
      default:
        throw UnsupportedError('unexpected bridge call: $member');
    }
  }
}

const _readyLoginOutcome = BridgeLoginOutcome(
  readiness: BridgeLoginReadiness.allReady,
  routes: <BridgeRouteLoginResult>[],
);

const _readMembers = <Symbol>{
  #bykcChosenCourses,
  #bykcCourseDetail,
  #bykcCourseFullDetail,
  #bykcCourseCatalog,
  #bykcCourses,
  #bykcProfile,
  #bykcStatistics,
  #cgyyDayInfo,
  #cgyyLockCode,
  #cgyyOrderDetail,
  #cgyyOrders,
  #cgyyPurposeTypes,
  #cgyySites,
  #classroomSearch,
  #hangzhouCgyyDayInfo,
  #hangzhouCgyyOrders,
  #hangzhouCgyySites,
  #evaluationAll,
  #evaluationAllOnRoute,
  #examArrangement,
  #grades,
  #gradesOverview,
  #examTerms,
  #judgeAssignment,
  #judgeAssignmentDetails,
  #judgeAssignments,
  #libbookAreaDetail,
  #libbookAreaSchedule,
  #libbookAreas,
  #libbookBookings,
  #libbookLibraries,
  #libbookSeats,
  #scheduleTerms,
  #scheduleToday,
  #scheduleWeek,
  #scheduleWeeks,
  #signinToday,
  #spocAssignment,
  #spocAssignments,
  #ygdkOverview,
  #ygdkOverviewOnRoute,
  #ygdkRecords,
  #ygdkRecordsOnRoute,
};

const _writeMembers = <Symbol, BridgeWriteOperation>{
  #prepareBykcSelectCourse: BridgeWriteOperation.bykcSelectCourse,
  #prepareBykcDeselectCourse: BridgeWriteOperation.bykcDeselectCourse,
  #prepareBykcSignCourse: BridgeWriteOperation.bykcSignCourse,
  #prepareSigninPerform: BridgeWriteOperation.signinPerform,
  #prepareLibbookReserve: BridgeWriteOperation.libbookReserve,
  #prepareLibbookCancelBooking: BridgeWriteOperation.libbookCancelBooking,
  #prepareYgdkSubmit: BridgeWriteOperation.ygdkSubmit,
  #prepareCgyySubmitReservation: BridgeWriteOperation.cgyySubmitReservation,
  #prepareCgyyCancelOrder: BridgeWriteOperation.cgyyCancelOrder,
  #prepareEvaluationSubmitCourses: BridgeWriteOperation.evaluationSubmitCourses,
  #prepareHangzhouCgyySubmitReservation:
      BridgeWriteOperation.hangzhouCgyySubmitReservation,
  #prepareHangzhouCgyyCancelOrder: BridgeWriteOperation.hangzhouCgyyCancelOrder,
};

BridgeWriteIntent _bridgeIntent(BridgeWriteOperation operation) =>
    BridgeWriteIntent(
      intentId: 'intent-${operation.name}',
      operation: operation,
      targetSummary: '安全摘要',
      resolvedRoute: BridgeConnectionMode.webVpn,
      warnings: const <String>[],
      expiresAt: 2000000000,
      requestDigest: 'digest-${operation.name}',
    );

String fixtureDescribeReadCall(Invocation invocation) {
  final named = invocation.namedArguments;
  return switch (invocation.memberName) {
    #bykcCourseFullDetail => 'bykcCourseFullDetail:id=${named[#id]}',
    #bykcCourseCatalog =>
      'bykcCourseCatalog:page=${named[#page]},size=${named[#size]},all=${named[#all]}',
    #bykcCourseDetail => 'bykcCourseDetail:id=${named[#id]}',
    #bykcCourses =>
      'bykcCourses:page=${named[#page]},size=${named[#size]},all=${named[#all]}',
    #cgyyDayInfo => 'cgyyDayInfo:siteId=${named[#siteId]},date=${named[#date]}',
    #cgyyOrderDetail => 'cgyyOrderDetail:id=${named[#id]}',
    #cgyyOrders => 'cgyyOrders:page=${named[#page]},size=${named[#size]}',
    #classroomSearch =>
      'classroomSearch:campus=${named[#campus]},date=${named[#date]}',
    #examArrangement => 'examArrangement:term=${named[#term]}',
    #grades => 'grades:term=${named[#term]}',
    #evaluationAllOnRoute =>
      'evaluationAllOnRoute:route=${(named[#route] as BridgeConnectionMode).name}',
    #judgeAssignment =>
      'judgeAssignment:courseId=${named[#courseId]},assignmentId=${named[#assignmentId]}',
    #judgeAssignmentDetails =>
      'judgeAssignmentDetails:keys=${(named[#keys] as List<BridgeJudgeAssignmentKey>).map((key) => '${key.courseId}/${key.assignmentId}').join(',')}',
    #judgeAssignments =>
      'judgeAssignments:includeExpired=${named[#includeExpired]}',
    #libbookAreaDetail => 'libbookAreaDetail:areaId=${named[#areaId]}',
    #libbookAreaSchedule => 'libbookAreaSchedule:areaId=${named[#areaId]}',
    #libbookAreas =>
      'libbookAreas:premisesId=${named[#premisesId]},storeyId=${named[#storeyId]},day=${named[#day]}',
    #libbookBookings =>
      'libbookBookings:page=${named[#page]},limit=${named[#limit]}',
    #libbookLibraries => 'libbookLibraries:day=${named[#day]}',
    #libbookSeats =>
      'libbookSeats:areaId=${named[#areaId]},day=${named[#day]},startTime=${named[#startTime]},endTime=${named[#endTime]}',
    #scheduleWeek => 'scheduleWeek:term=${named[#term]},week=${named[#week]}',
    #scheduleWeeks => 'scheduleWeeks:term=${named[#term]}',
    #spocAssignment => 'spocAssignment:assignmentId=${named[#assignmentId]}',
    #ygdkRecords => 'ygdkRecords:page=${named[#page]},size=${named[#size]}',
    #ygdkOverviewOnRoute =>
      'ygdkOverviewOnRoute:route=${(named[#route] as BridgeConnectionMode).name}',
    #ygdkRecordsOnRoute =>
      'ygdkRecordsOnRoute:route=${(named[#route] as BridgeConnectionMode).name},page=${named[#page]},size=${named[#size]}',
    _ => _symbolName(invocation.memberName),
  };
}

String _symbolName(Symbol symbol) =>
    symbol.toString().substring(8, symbol.toString().length - 2);

String fixtureResultText(FeatureResult result) => <String>[
  if (result.summary case final summary?) summary,
  for (final detail in result.details) ...<String>[
    detail.title,
    if (detail.subtitle case final subtitle?) subtitle,
    for (final field in detail.fields) ...<String>[field.label, field.value],
  ],
].join('|');
