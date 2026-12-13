import 'package:clock/clock.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

/// 模拟 Core 同一次读取的观测。过期与最近一次读取未核实是两种不同状态。
class BusinessCalendar {
  bool expired = false, mismatch = false, missing = false;
  int chosenAge = 0;
  bool chosenMismatch = false;
  final entries = <AgendaEntry>[];

  List<AgendaSource> sources({
    bool staleSchedule = false,
    bool missingWeek = false,
  }) {
    final now = clock.now().millisecondsSinceEpoch ~/ 1000;
    AgendaSource source(
      AgendaFeature feature,
      AgendaCacheKind kind, {
      bool stale = false,
    }) {
      final chosen = feature == AgendaFeature.bykc;
      final verified = stale ? 0 : now - (chosen ? chosenAge : 0);
      final orders = feature == AgendaFeature.cgyy;
      final scope = AgendaCacheScope(
        route: ConnectionMode.direct,
        kind: kind,
        term: feature == AgendaFeature.schedule || feature == AgendaFeature.exam
            ? 'T'
            : null,
        page: orders ? 0 : null,
        size: orders ? 20 : null,
      );
      return AgendaSource(
        feature: feature,
        observations: [
          if (!orders || !missing)
            AgendaObservation(
              scope: scope,
              fetchedAt: verified,
              lastVerifiedAt: verified,
              lastAttemptAt: orders && mismatch || chosen && chosenMismatch
                  ? verified + 1
                  : verified,
              lastAttemptSucceeded: true,
              completeness: AgendaCompleteness.complete,
            ),
        ],
        missingScopes: [
          if (orders && missing) scope,
          if (feature == AgendaFeature.schedule && missingWeek)
            AgendaCacheScope(
              kind: AgendaCacheKind.scheduleWeek,
              term: 'T',
              week: 2,
              route: ConnectionMode.direct,
            ),
        ],
        unprojectableCount: 0,
      );
    }

    return [
      source(
        AgendaFeature.schedule,
        AgendaCacheKind.scheduleWeeks,
        stale: staleSchedule,
      ),
      source(AgendaFeature.exam, AgendaCacheKind.exams),
      source(AgendaFeature.bykc, AgendaCacheKind.bykcChosen),
      source(AgendaFeature.cgyy, AgendaCacheKind.cgyyOrders, stale: expired),
    ];
  }

  void enroll({bool incomplete = false}) {
    final timing = AgendaTiming(
      kind: AgendaTimingKind.period,
      start: agendaTime(DateTime.utc(2026, 12, 14, 15)),
      end: incomplete ? null : agendaTime(DateTime.utc(2026, 12, 14, 16)),
    );
    entries.add(
      AgendaEntry(
        timing: timing,
        soon: false,
        completed: false,
        hidden: false,
        school: SchoolAgendaItem(
          key: SchoolAgendaKey(source: 'bykc', upstreamId: '99'),
          timing: timing,
          title: '已选课程',
          subtitle: '',
          statusLabel: '',
          homeTodo: true,
          upstreamStatus: AgendaUpstreamStatus(
            feature: AgendaFeature.bykc,
            completed: false,
          ),
          navigation: AgendaNavigation(
            feature: AgendaFeature.bykc,
            bykcCourseId: 99,
          ),
        ),
      ),
    );
  }

  void reserve({bool active = true, bool incomplete = false}) {
    final timing = AgendaTiming(
      kind: AgendaTimingKind.period,
      start: agendaTime(DateTime.utc(2026, 12, 14, 15)),
      end: incomplete ? null : agendaTime(DateTime.utc(2026, 12, 14, 16)),
    );
    entries.add(
      AgendaEntry(
        timing: timing,
        soon: false,
        completed: false,
        hidden: false,
        school: SchoolAgendaItem(
          key: SchoolAgendaKey(source: 'cgyy', upstreamId: '1'),
          timing: timing,
          title: '合成预约',
          subtitle: '',
          statusLabel: '',
          homeTodo: active,
          upstreamStatus: AgendaUpstreamStatus(
            feature: AgendaFeature.cgyy,
            completed: false,
            orderStatus: active ? 1 : 2,
          ),
          navigation: AgendaNavigation(feature: AgendaFeature.cgyy, orderId: 1),
        ),
      ),
    );
  }
}
