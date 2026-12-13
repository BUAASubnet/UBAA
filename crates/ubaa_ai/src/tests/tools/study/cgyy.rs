use super::super::fixture::ACCOUNT;
use super::{Coverage, Ordering, Permission, Setup, StudyState, Tool, ToolContext, ToolError, at};
use crate::campus::{Answer, CampusQuery, CampusTask, Source};
use chrono::Utc;
use serde_json::json;
use ubaa_core::facade::*;

fn repository(f: &Setup) -> OfflineRepository {
    OfflineRepository::open(
        &f.root.0,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap()
}

fn scope(page: i32) -> CacheScope {
    CacheScope {
        route: ConnectionMode::WebVpn,
        query: CacheQuery::CgyyOrders { page, size: 20 },
    }
}

fn publish(f: &Setup, order: CachedCgyyOrder, page: i32, pages: i32, age: i64) {
    let mut repo = repository(f);
    let ticket = repo.begin_read(scope(page)).unwrap();
    assert_eq!(
        repo.publish(
            &ticket,
            CachePayload::CgyyOrders(CachedCgyyOrdersPage {
                content: vec![order],
                total_elements: 20 * (pages - 1) + 1,
                total_pages: pages,
                size: 20,
                number: page,
            }),
            Utc::now().timestamp() - age,
            CacheCompleteness::Complete
        )
        .unwrap(),
        CachePublication::Stored
    );
}

fn room(f: &Setup) -> CachedCgyyOrder {
    let day = f.request.from;
    CachedCgyyOrder {
        id: 7_654_321,
        order_status: Some(1),
        check_status: Some(1),
        venue_name: Some("私密场馆".into()),
        venue_space_name: Some("私密房号".into()),
        theme: Some("私密主题".into()),
        purpose_type_name: Some("私密用途".into()),
        reservation_start_date: Some(format!("{day} 08:50:00")),
        reservation_end_date: Some(format!("{day} 10:00:00")),
        ..Default::default()
    }
}

pub(super) fn reserve(f: &Setup) {
    publish(f, room(f), 0, 1, 0);
}

fn query(f: &Setup, task: CampusTask) -> CampusQuery {
    CampusQuery {
        from: f.request.from,
        to: f.request.to,
        task,
        include_titles: true,
        include_locations: true,
    }
}

fn free(f: &Setup) -> CampusQuery {
    query(
        f,
        CampusTask::Study {
            start_minute: 480,
            end_minute: 720,
            min_minutes: 60,
        },
    )
}

#[tokio::test]
async fn cgyy_study_skips_reserved_hour_and_only_reports_overlap_times() {
    let f = Setup::new(Some(0));
    reserve(&f);
    let result = f
        .tool
        .call(&mut ToolContext::new(), f.request.clone())
        .await
        .unwrap();
    let day = f.request.from;
    assert_eq!(
        result.options[0].interval.start,
        at(day, "10:00").recurrence_id()
    );
    let (_, free) = f.campus.query(&free(&f)).await.unwrap();
    let Answer::Study { slots } = &free.model.answer else {
        panic!()
    };
    assert_eq!(slots[0].start, at(day, "10:00").recurrence_id());
    let (_, overlaps) = f
        .campus
        .query(&query(&f, CampusTask::Conflicts))
        .await
        .unwrap();
    let conflicts = &overlaps.conflicts;
    assert_eq!(
        overlaps.model.answer,
        Answer::Conflicts {
            count: conflicts.len()
        }
    );
    let room = overlaps
        .ui
        .iter()
        .find(|r| r.title == "研讨室预约")
        .unwrap();
    assert!(room.location.is_none());
    let overlap = conflicts.iter().find(|c| c.ids.contains(&room.id)).unwrap();
    assert_eq!(overlap.interval.start, at(day, "08:50").recurrence_id());
    assert_eq!(overlap.interval.end, at(day, "09:00").recurrence_id());
    assert_eq!(result.conflicts, Some(conflicts.len()));
    for body in [json!(result), json!(free.model), json!(overlaps.model)] {
        assert!(
            body["sources"]
                .as_array()
                .unwrap()
                .contains(&json!({"source":"cgyy","state":"complete"}))
        );
        for private in ["私密", "7654321", "个人约会", "私人地点"] {
            assert!(!body.to_string().contains(private));
        }
    }
}

async fn incomplete(f: &Setup, state: Coverage) {
    let (_, result) = f.campus.query(&free(f)).await.unwrap();
    assert_eq!(result.model.answer, Answer::Unknown);
    let plan = f
        .tool
        .call(&mut ToolContext::new(), f.request.clone())
        .await
        .unwrap();
    assert_eq!(plan.state, StudyState::Incomplete);
    assert_eq!(plan.options.len(), 0);
    assert!(
        plan.sources
            .iter()
            .any(|s| s.source == Source::Cgyy && s.state == state)
    );
}

#[tokio::test]
async fn cgyy_incomplete_or_old_orders_never_prove_free_time() {
    let f = Setup::new(Some(0));
    let mut repo = repository(&f);
    repo.invalidate(
        ConnectionMode::WebVpn,
        &CacheInvalidation::Cgyy {
            order_id: Some(7_654_321),
            site_id: None,
            date: None,
        },
    )
    .unwrap();
    incomplete(&f, Coverage::Missing).await;
    let mut tomorrow = query(&f, CampusTask::Conflicts);
    tomorrow.from += chrono::Duration::days(1);
    let (_, conflicts) = f.campus.query(&tomorrow).await.unwrap();
    assert_eq!(conflicts.model.answer, Answer::Unknown);
    let mut partial = room(&f);
    partial.reservation_end_date = None;
    publish(&f, partial, 0, 1, 0);
    incomplete(&f, Coverage::Partial).await;
    publish(&f, room(&f), 0, 1, 300);
    incomplete(&f, Coverage::Stale).await;
    reserve(&f);
    let ticket = repo.begin_read(scope(0)).unwrap();
    repo.record_failure(&ticket, Utc::now().timestamp())
        .unwrap();
    incomplete(&f, Coverage::Partial).await;
}

#[tokio::test]
async fn cgyy_missing_page_preserves_known_conflicts_and_rechecks_before_selection() {
    let f = Setup::new(Some(0));
    f.tool
        .call(&mut ToolContext::new(), f.request.clone())
        .await
        .unwrap();
    let plan = f.plan();
    let mut cancelled = room(&f);
    cancelled.id += 1;
    cancelled.order_status = Some(2);
    publish(&f, cancelled, 0, 2, 0);
    incomplete(&f, Coverage::Partial).await;
    let (_, known) = f
        .campus
        .query(&query(&f, CampusTask::Conflicts))
        .await
        .unwrap();
    assert_eq!(known.model.answer, Answer::Conflicts { count: 1 });
    publish(&f, room(&f), 1, 2, 0);
    let (_, result) = f.campus.query(&free(&f)).await.unwrap();
    let Answer::Study { slots } = result.model.answer else {
        panic!()
    };
    assert_eq!(slots[0].start, at(f.request.from, "10:00").recurrence_id());
    assert!(matches!(
        plan.select(Permission::Full, &[1]).await,
        Err(ToolError::Clarify)
    ));
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn cgyy_cancelled_or_rejected_do_not_block() {
    let f = Setup::new(Some(0));
    reserve(&f);
    for (status, check) in [(2, 1), (1, -2)] {
        let mut order = room(&f);
        order.order_status = Some(status);
        order.check_status = Some(check);
        publish(&f, order, 0, 1, 0);
        let (_, result) = f.campus.query(&free(&f)).await.unwrap();
        let Answer::Study { slots } = result.model.answer else {
            panic!()
        };
        assert_eq!(slots[0].start, at(f.request.from, "09:00").recurrence_id());
    }
}

#[tokio::test]
async fn cgyy_only_refresh_stops_on_account_change() {
    let f = Setup::new(Some(0));
    publish(&f, room(&f), 0, 1, 300);
    let generation = f.root.0.join("account-generation.v1");
    let campus = f.campus.clone().with_refresh(move |request| {
        assert_eq!(request.features, [ReadonlyFeature::Cgyy]);
        assert_eq!(request.scope.route, ConnectionMode::WebVpn);
        std::fs::write(&generation, "UBAA1:2").unwrap();
        async { None }
    });
    let error = campus
        .call(&mut ToolContext::new(), free(&f))
        .await
        .unwrap_err();
    assert_eq!(
        error.kind(),
        rig_core::tool::ToolErrorKind::PermissionDenied
    );
}

#[tokio::test]
async fn cgyy_conflict_exact_room_interval_stays_on_card() {
    let f = Setup::new(Some(0));
    let day = f.request.from;
    let mut order = room(&f);
    order.reservation_start_date = Some(format!("{day} 09:15:00"));
    publish(&f, order, 0, 1, 0);
    super::occupy(&f.host.store, day, "09:00", "10:30");
    let (_, result) = f
        .campus
        .query(&query(&f, CampusTask::Conflicts))
        .await
        .unwrap();
    let wire = json!(result.model);
    assert!(!wire.to_string().contains("09:15"));
    assert!(!wire.to_string().contains("10:00"));
    assert_eq!(wire["answer"], json!({"kind":"conflicts", "count":2}));
    assert!(result.ui.iter().any(|row| row.source == Source::Cgyy));
    assert_eq!(
        result.conflicts[1].interval.start,
        at(day, "09:15").recurrence_id()
    );
    assert_eq!(
        result.conflicts[1].interval.end,
        at(day, "10:00").recurrence_id()
    );
}

#[tokio::test]
async fn cgyy_hangzhou_ignores_beijing_orders_and_only_an_explicit_scope_excludes_them() {
    let scope = AccountScope {
        detected_campus: Some(CampusArea::Hangzhou),
        ..AccountScope::default()
    };
    let f = Setup::with_scope(Some(0), scope);
    reserve(&f);
    let result = f
        .tool
        .call(&mut ToolContext::new(), f.request.clone())
        .await
        .unwrap();
    assert_eq!(
        result.options[0].interval.start,
        at(f.request.from, "09:00").recurrence_id()
    );
    assert!(!result.sources.iter().any(|s| s.source == Source::Cgyy));
    assert_eq!(result.conflicts, Some(1));
    super::super::fixture::oversized_orders(&f.root.0);
    let plan = f.plan();
    assert!(plan.select(Permission::Full, &[1]).await.is_ok());
    let f = Setup::with_scope(
        Some(0),
        AccountScope {
            campus_preference: CampusPreference::Beijing,
            ..scope
        },
    );
    publish(&f, room(&f), 0, 1, 300);
    incomplete(&f, Coverage::Stale).await;
}
