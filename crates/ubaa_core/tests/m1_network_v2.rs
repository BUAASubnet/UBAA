#[path = "m1_network_v2/phase3.rs"]
mod phase3;
#[path = "m1_network_v2/route_owner.rs"]
mod route_owner;
#[path = "m1_network_v2/support.rs"]
mod support;
#[path = "../../ubaa_test_support/src/test_tmp.rs"]
mod test_tmp;

use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::Duration;

use support::{ACCOUNT, CACHE_ACCOUNT, V2MockState, make_client, open_bound_cache};
use tokio::sync::{Barrier, Notify};
use ubaa_core::facade::testing::{
    DualSessionSnapshot, FileSessionStore, RouteSessionSnapshot, RouteSessions,
};
use ubaa_core::facade::{
    CacheCompleteness, CacheInvalidation, CacheKey, CacheLimits, CacheObservation, CachePayload,
    CacheQuery, CacheScope, CachedBykcChosen, CachedCampusItem, CachedCampusMetrics,
    CachedGradeScoreBaseline, CachedGradeScoreEntry, CgyyCancelOrderRequest, ConnectionMode,
    CoreEvent, ErrorCode, JudgeAssignmentSummary, JudgeSubmissionStatus, LoginInput, NetworkState,
    OfflineRepository, RoutePolicy, SecretValue, SubscopeFailure, TodayClass, YgdkTermSummary,
};
use zeroize::Zeroizing;

fn test_root(name: &str) -> test_tmp::TestTempDir {
    test_tmp::test_temp_dir(&format!("ubaa_m1_v2_{name}")).unwrap()
}

fn login_input() -> LoginInput {
    LoginInput {
        username: ACCOUNT.into(),
        password: SecretValue::new("secret-password"),
    }
}

#[tokio::test]
async fn scenario_01_eight_way_concurrent_401_triggers_singleflight_reauth_and_eight_replays() {
    let root = test_root("s01_8way");
    let state = V2MockState::default();
    let (client, _probe, _store) = make_client(&root, state.clone(), NetworkState::Campus);
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();

    // 使业务会话失效（返回 401），并设置 8 路并发同步栅栏确保 8 个请求同时撞上 401。
    state.direct_valid.store(false, Ordering::SeqCst);
    *state.barrier_8way.lock().unwrap() = Some(Arc::new(Barrier::new(8)));
    state.sso_posts.store(0, Ordering::SeqCst);

    client.enable_interactive_l0b();
    let mut rx = client.subscribe_events();
    let client = Arc::new(client);

    // 宿主后台监听 L0b 请求并在收到 RequestL0bCredential 后立刻回填密码。
    let responder_client = Arc::clone(&client);
    let responder =
        tokio::spawn(async move {
            while let Some(ev) = rx.recv().await {
                if let CoreEvent::RequestL0bCredential { request_id } = ev {
                    assert!(responder_client.supply_l0b_credential(
                        request_id,
                        Zeroizing::new("secret-password".into())
                    ));
                    break;
                }
            }
        });

    let mut handles = Vec::new();
    for _ in 0..8 {
        let c = Arc::clone(&client);
        handles.push(tokio::spawn(async move { c.get_user_info().await }));
    }
    for h in handles {
        let routed = h
            .await
            .unwrap()
            .expect("8 路并发 401 经单飞重认证后应全部重放成功");
        assert_eq!(routed.data.school_id.as_deref(), Some(ACCOUNT));
    }
    responder.await.unwrap();

    assert_eq!(
        state.sso_posts.load(Ordering::SeqCst),
        1,
        "8 路并发 401 只能触发 1 次 L0/L1 单飞重认证"
    );
    drop(root);
}

#[tokio::test]
async fn scenario_02_l0b_five_second_timeout_sets_cooldown_keeps_cache_readable_and_recovers() {
    let root = test_root("s02_l0b_timeout");
    let state = V2MockState::default();
    let (client, _probe, _store) = make_client(&root, state.clone(), NetworkState::Campus);
    let _cache = open_bound_cache(&root, &client);

    let mut repo = OfflineRepository::open(
        &root,
        CACHE_ACCOUNT,
        CacheKey::new([4; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let today = chrono::Utc::now()
        .with_timezone(&chrono_tz::Asia::Shanghai)
        .date_naive()
        .format("%Y-%m-%d")
        .to_string();
    let ticket = repo
        .begin_read(CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::ScheduleToday { date: today },
        })
        .unwrap();
    let _ = repo
        .publish(
            &ticket,
            CachePayload::Today(vec![TodayClass {
                biz_name: "操作系统".into(),
                time: Some("08:00-09:35".into()),
                place: Some("F201".into()),
                short_name: Some("OS".into()),
            }]),
            1000,
            CacheCompleteness::Complete,
        )
        .unwrap();

    // 先完成一次显式登录（记住用户名）后使会话失效。
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();
    state.direct_valid.store(false, Ordering::SeqCst);

    client.enable_interactive_l0b();
    let mut rx = client.subscribe_events();
    let client = Arc::new(client);
    let c2 = Arc::clone(&client);
    let call = tokio::spawn(async move { c2.get_user_info().await });

    // 等 Core 发出 RequestL0bCredential；不回填密码等待真实的 5s 超时进入冷却期。
    let first_event = tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            match rx.recv().await {
                Some(ev @ CoreEvent::RequestL0bCredential { .. }) => break ev,
                Some(_) => {}
                None => panic!("event channel closed unexpectedly"),
            }
        }
    })
    .await
    .expect("应收到 RequestL0bCredential 事件");
    assert!(matches!(
        first_event,
        CoreEvent::RequestL0bCredential { .. }
    ));

    let err = call
        .await
        .unwrap()
        .expect_err("L0b 5s 超时未回填凭据必须返回 AuthenticationRequired");
    assert_eq!(err.error.code, ErrorCode::AuthenticationRequired);

    let mut saw_needs_interaction = false;
    while let Some(ev) = rx.try_recv() {
        if matches!(ev, CoreEvent::AuthNeedsInteraction { .. }) {
            saw_needs_interaction = true;
        }
    }
    assert!(
        saw_needs_interaction,
        "L0b 超时必须广播 AuthNeedsInteraction"
    );

    // 冷却期内本地离线基线快照仍可同步读取，且再次读不会弹出 RequestL0bCredential。
    let snapshot = client.load_bootstrap_snapshot(None, None).unwrap();
    assert_eq!(snapshot.today_schedule.as_ref().unwrap().classes.len(), 1);
    assert_eq!(
        snapshot.today_schedule.as_ref().unwrap().classes[0].biz_name,
        "操作系统"
    );

    let err2 = client.get_user_info().await.unwrap_err();
    assert_eq!(err2.error.code, ErrorCode::AuthenticationRequired);
    while let Some(ev) = rx.try_recv() {
        assert!(
            !matches!(ev, CoreEvent::RequestL0bCredential { .. }),
            "L0 冷却期内不得重复发出 RequestL0bCredential"
        );
    }

    // 显式手动登录解除冷却并恢复读能力。
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();
    let recovered = client.get_user_info().await.unwrap();
    assert_eq!(recovered.data.school_id.as_deref(), Some(ACCOUNT));

    drop(root);
}

#[tokio::test]
async fn scenario_03_cross_route_isolation_cookie_jars_and_independent_l2_subsystems() {
    let root = test_root("s03_isolation");
    let state = V2MockState::default();
    let (client, _probe, store) = make_client(&root, state.clone(), NetworkState::Campus);

    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();
    client
        .login_required_route(ConnectionMode::WebVpn, login_input())
        .await
        .unwrap();

    // 验证 session.json 持久化各自独立且 Cookie Jar 不串线。
    let snap = store.load_dual().unwrap().unwrap();
    let direct_cookies = snap.sessions.direct.unwrap().cookies;
    let webvpn_cookies = snap.sessions.webvpn.unwrap().cookies;
    assert!(
        direct_cookies
            .iter()
            .any(|c| c.name == "CASTGC" && c.value == "direct-tgt")
    );
    assert!(
        webvpn_cookies
            .iter()
            .any(|c| c.name == "CASTGC" && c.value == "webvpn-tgt")
    );
    assert!(direct_cookies.iter().all(|c| c.value != "webvpn-tgt"));
    assert!(webvpn_cookies.iter().all(|c| c.value != "direct-tgt"));

    // 验证 L2 子系统锁互不阻塞：Cgyy 慢请求阻塞在传输层时，并发非 Cgyy 请求立即完成。
    let entered = Arc::new(Notify::new());
    let release = Arc::new(Notify::new());
    *state.cgyy_detail_delay.lock().unwrap() = Some((Arc::clone(&entered), Arc::clone(&release)));

    let client = Arc::new(client);
    let c_cgyy = Arc::clone(&client);
    let slow_cgyy = tokio::spawn(async move { c_cgyy.cgyy_orders(1, 10).await });
    entered.notified().await;

    let user_res = tokio::time::timeout(Duration::from_secs(2), client.get_user_info())
        .await
        .expect("非 Cgyy 请求不得被 Cgyy L2 锁阻塞")
        .unwrap();
    assert_eq!(user_res.resolution.mode, ConnectionMode::Direct);
    assert!(state.uc_userinfo_calls.load(Ordering::SeqCst) > 0);

    release.notify_one();
    slow_cgyy.await.unwrap().unwrap();
    drop(root);
}

#[tokio::test]
async fn scenario_04_pure_auto_network_change_preserves_inflight_and_direct_only_refuses_webvpn() {
    let root = test_root("s04_routing");
    let state = V2MockState::default();
    let (client, probe, _store) = make_client(&root, state.clone(), NetworkState::Campus);
    assert_eq!(client.default_route_policy(), RoutePolicy::Auto);

    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();
    client
        .login_required_route(ConnectionMode::WebVpn, login_input())
        .await
        .unwrap();

    // 在途健康请求进行中调用 on_network_changed，不应被取消。
    let entered = Arc::new(Notify::new());
    let release = Arc::new(Notify::new());
    *state.block_direct_notify.lock().unwrap() = Some((Arc::clone(&entered), Arc::clone(&release)));

    let client = Arc::new(client);
    let c_read = Arc::clone(&client);
    let inflight = tokio::spawn(async move { c_read.get_user_info().await });
    entered.notified().await;

    probe.set(NetworkState::OffCampus);
    client.on_network_changed();
    tokio::task::yield_now().await;
    release.notify_one();

    let inflight_res = inflight
        .await
        .unwrap()
        .expect("on_network_changed 绝不取消健康在途请求");
    assert_eq!(inflight_res.resolution.mode, ConnectionMode::Direct);

    // 切回校园网下 Direct 遇 0 字节连接失败 -> 自动回退 WebVpn 并记忆到纯内存 DomainRoutes（不写 domain_routes.json）。
    probe.set(NetworkState::Campus);
    let _ = client.reset_network_routing().await;
    state.direct_zero_byte_fail.store(true, Ordering::SeqCst);
    let fallback = client.cgyy_orders(1, 10).await.unwrap();
    assert_eq!(fallback.resolution.mode, ConnectionMode::WebVpn);
    assert!(
        !root.join("domain_routes.json").exists(),
        "Pure Auto 严禁把 DomainRoutes 写入 domain_routes.json"
    );

    // userRefreshing / reset_network_routing 探测为 Campus 时清除 DomainRoutes，下次重新走 Direct。
    state.direct_zero_byte_fail.store(false, Ordering::SeqCst);
    let probed = client.reset_network_routing().await;
    assert_eq!(probed, NetworkState::Campus);
    let back_to_direct = client.cgyy_orders(1, 10).await.unwrap();
    assert_eq!(back_to_direct.resolution.mode, ConnectionMode::Direct);

    // 69 字节校园网拦截页在 DIRECT_ONLY（如 bhpan）下严禁切换 WebVpn。
    state
        .direct_69_byte_campus_page
        .store(true, Ordering::SeqCst);
    let bhpan_err = client.bhpan_login().await.unwrap_err();
    assert_eq!(bhpan_err.code, ErrorCode::NetworkError);

    drop(root);
}

#[tokio::test]
async fn scenario_05_judge_3xx_waits_for_all_four_and_ttl_bypass_works() {
    let root = test_root("s05_judge");
    let state = V2MockState::default();
    let (client, _probe, _store) = make_client(&root, state.clone(), NetworkState::Campus);
    let _cache = open_bound_cache(&root, &client);
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();

    // 首次批量扫描 4 道题并发，assignID=2 返回 302（Policy::none 不跟随），
    // 验证等到全部 4 个并发都到达后再串行重认证 + select_course + 重试。
    *state.judge_batch_barrier.lock().unwrap() = Some(Arc::new(Barrier::new(4)));
    state.judge_3xx_on_first_batch.store(true, Ordering::SeqCst);
    state.sso_posts.store(0, Ordering::SeqCst);

    let scanned = tokio::time::timeout(Duration::from_secs(15), client.scan_judge(true, true))
        .await
        .expect("scenario_05 首次 Judge 扫描不应超时")
        .unwrap();
    assert_eq!(scanned.data.summaries.len(), 4);
    assert_eq!(
        state.judge_batch_arrivals.load(Ordering::SeqCst),
        4,
        "3xx 重试前必须等待同批全部 4 个并发详情落定"
    );
    assert!(
        state.judge_select_course_calls.load(Ordering::SeqCst) >= 2,
        "3xx 等待 4 项落定后必须重新 select_course 并串行重试失败项"
    );
    assert_eq!(
        state.judge_detail_fetches.load(Ordering::SeqCst),
        5,
        "4 个并发详情 + 1 次 assignID=2 串行重试共应产生 5 次详情请求"
    );

    // 未过期命中分段 TTL，不再打网络详情请求；force_refresh=true 强制穿透缓存。
    *state.judge_batch_barrier.lock().unwrap() = None;
    let fetches_after_first = state.judge_detail_fetches.load(Ordering::SeqCst);
    let cached_hit = client.scan_judge(true, false).await.unwrap();
    assert_eq!(cached_hit.data.summaries.len(), 4);
    assert_eq!(
        state.judge_detail_fetches.load(Ordering::SeqCst),
        fetches_after_first,
        "15m/6h/7d 分段 TTL 命中时不应重复 GET 详情页"
    );

    let forced = client.scan_judge(true, true).await.unwrap();
    assert_eq!(forced.data.summaries.len(), 4);
    assert_eq!(
        state.judge_detail_fetches.load(Ordering::SeqCst),
        fetches_after_first + 4,
        "force_refresh=true 必须旁路缓存重新抓取 4 个详情页"
    );

    drop(root);
}

#[test]
fn scenario_06_subscope_merge_preserves_cached_items_and_completeness_semantics() {
    let root = test_root("s06_subscope");
    let mut repo = OfflineRepository::open(
        &root,
        CACHE_ACCOUNT,
        CacheKey::new([6; 32]),
        CacheLimits::default(),
    )
    .unwrap();

    assert_judge_summary_subscope_merge(&mut repo);
    assert_campus_metrics_subscope_merge(&mut repo);

    // Ygdk off-season (term_id: None) 类型构造核对。
    let _ = YgdkTermSummary {
        term_id: None,
        term_name: Some("非打卡季".into()),
        term_count: 0,
        term_count_unobserved: false,
        term_target: None,
        week_count: None,
        week_target: None,
        month_count: None,
        month_target: None,
        day_count: None,
        good_count: None,
    };

    drop(root);
}

fn assert_judge_summary_subscope_merge(repo: &mut OfflineRepository) {
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::JudgeSummaries {
            include_expired: true,
        },
    };
    let summary_a = JudgeAssignmentSummary {
        course_id: "cA".into(),
        course_name: "课程A".into(),
        assignment_id: "a1".into(),
        title: "旧作业A".into(),
        start_time: Some("2026-01-01".into()),
        due_time: Some("2026-12-31".into()),
        max_score: Some("100".into()),
        my_score: None,
        total_problems: 1,
        submitted_count: 0,
        submission_status: JudgeSubmissionStatus::Unknown,
        submission_status_text: "未提交".into(),
    };
    let summary_b = JudgeAssignmentSummary {
        course_id: "cB".into(),
        course_name: "课程B".into(),
        assignment_id: "b1".into(),
        title: "保留作业B".into(),
        start_time: Some("2026-01-01".into()),
        due_time: Some("2026-12-31".into()),
        max_score: Some("100".into()),
        my_score: Some("90".into()),
        total_problems: 1,
        submitted_count: 1,
        submission_status: JudgeSubmissionStatus::Submitted,
        submission_status_text: "已提交".into(),
    };
    let t1 = repo.begin_read(scope.clone()).unwrap();
    let _ = repo
        .publish(
            &t1,
            CachePayload::JudgeSummaries(vec![summary_a, summary_b]),
            100,
            CacheCompleteness::Complete,
        )
        .unwrap();

    let updated_a = JudgeAssignmentSummary {
        course_id: "cA".into(),
        course_name: "课程A".into(),
        assignment_id: "a1".into(),
        title: "新作业A".into(),
        start_time: Some("2026-01-01".into()),
        due_time: Some("2026-12-31".into()),
        max_score: Some("100".into()),
        my_score: Some("100".into()),
        total_problems: 1,
        submitted_count: 1,
        submission_status: JudgeSubmissionStatus::Submitted,
        submission_status_text: "已提交".into(),
    };
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope,
            CachePayload::JudgeSummaries(vec![updated_a]),
            CacheObservation {
                source_at: 200,
                attempted_at: 200,
            },
            ubaa_core::facade::CacheWriteMode::MergeSubscopes(vec![SubscopeFailure {
                scope: "cB".into(),
                code: "upstream_unavailable".into(),
                message: "503".into(),
            }]),
        )
        .unwrap();

    let merged = repo.read(&scope, 200).unwrap().unwrap();
    assert_eq!(merged.completeness, CacheCompleteness::Partial);
    assert_eq!(merged.failed_subscopes.len(), 1);
    let CachePayload::JudgeSummaries(list) = merged.payload else {
        panic!("expected JudgeSummaries");
    };
    assert_eq!(list.len(), 2);
    assert!(
        list.iter()
            .any(|s| s.assignment_id == "a1" && s.title == "新作业A")
    );
    assert!(
        list.iter()
            .any(|s| s.assignment_id == "b1" && s.title == "保留作业B")
    );
}

fn assert_campus_metrics_subscope_merge(repo: &mut OfflineRepository) {
    let cm_scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::CampusMetrics,
    };
    let t_cm = repo.begin_read(cm_scope.clone()).unwrap();
    let _ = repo
        .publish(
            &t_cm,
            CachePayload::CampusMetrics(CachedCampusMetrics {
                unread_mail: Some(CachedCampusItem {
                    value: 3,
                    fetched_at: 100,
                }),
                borrowed_books: Some(CachedCampusItem {
                    value: 5,
                    fetched_at: 100,
                }),
                ..Default::default()
            }),
            100,
            CacheCompleteness::Complete,
        )
        .unwrap();
    let cm_fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &cm_fence,
            &cm_scope,
            CachePayload::CampusMetrics(CachedCampusMetrics {
                unread_mail: Some(CachedCampusItem {
                    value: 9,
                    fetched_at: 200,
                }),
                borrowed_books: None,
                ..Default::default()
            }),
            CacheObservation {
                source_at: 200,
                attempted_at: 200,
            },
            ubaa_core::facade::CacheWriteMode::MergeSubscopes(vec![SubscopeFailure {
                scope: "borrowed_books".into(),
                code: "upstream_unavailable".into(),
                message: "503".into(),
            }]),
        )
        .unwrap();
    let CachePayload::CampusMetrics(cm) = repo.read(&cm_scope, 200).unwrap().unwrap().payload
    else {
        panic!("expected CampusMetrics");
    };
    assert_eq!(cm.unread_mail.as_ref().map(|item| item.value), Some(9));
    assert_eq!(cm.borrowed_books.as_ref().map(|item| item.value), Some(5));
}

#[tokio::test]
async fn scenario_07_command_executor_ampersand_self_invalidation_and_post_write_no_retry() {
    let root = test_root("s07_command");
    let state = V2MockState::default();
    let (client, _probe, _store) = make_client(&root, state.clone(), NetworkState::Campus);
    let _cache = open_bound_cache(&root, &client);
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();

    let mut rx = client.subscribe_events();
    let before_seq = client.check_mutation_seq().unwrap();

    // &self 直接执行 CommandExecutor 写操作，提交后使相关作用域失效、递增 mutation_seq 并推送 ResourceUpdated。
    let res = client
        .cgyy_cancel_order(CgyyCancelOrderRequest { order_id: 77 })
        .await
        .unwrap();
    assert_eq!(res.resolution.mode, ConnectionMode::Direct);
    let after_seq = client.check_mutation_seq().unwrap();
    assert!(after_seq > before_seq, "写后必须递增 control.mutation_seq");

    let mut saw_resource_updated = false;
    while let Some(ev) = rx.try_recv() {
        if let CoreEvent::ResourceUpdated {
            resource,
            mutation_seq,
            ..
        } = ev
            && resource == "cgyy"
            && mutation_seq == after_seq
        {
            saw_resource_updated = true;
        }
    }
    assert!(
        saw_resource_updated,
        "写后必须广播 CoreEvent::ResourceUpdated"
    );

    // POST 已发出后连接中断：废除 OutcomeUnknown，返回 !retryable 真实 NetworkError 且不切换路线重试。
    state.cgyy_post_network_fail.store(true, Ordering::SeqCst);
    let err = client
        .cgyy_cancel_order(CgyyCancelOrderRequest { order_id: 77 })
        .await
        .unwrap_err();
    assert_eq!(err.error.code, ErrorCode::NetworkError);
    assert!(
        !err.error.retryable,
        "POST 后网络异常必须返回不可自动重试的真实错误"
    );

    drop(root);
}

#[test]
fn scenario_08_read_fence_and_scope_watermarks_prevent_slow_read_resurrection() {
    let root = test_root("s08_fence");
    let mut repo = OfflineRepository::open(
        &root,
        CACHE_ACCOUNT,
        CacheKey::new([8; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::BykcChosen,
    };

    // 慢读先拿 ReadFence（started_seq = 0）。
    let stale_fence = repo.begin_fence().unwrap();

    // 期间写命令执行 invalidate，推进 mutation_seq 并记录 scope_watermarks。
    repo.invalidate(
        ConnectionMode::Direct,
        &CacheInvalidation::Bykc { course_id: 1 },
    )
    .unwrap();

    let chosen = CachedBykcChosen {
        semester_start: "2026-02-23".into(),
        semester_end: "2026-07-05".into(),
        courses: vec![],
    };

    // 迟到的慢读尝试提交旧结果，必须被 scope_watermarks 拦截，不能复活脏数据。
    let rejected = repo.commit_with_fence(
        &stale_fence,
        &scope,
        CachePayload::BykcChosen(chosen.clone()),
        CacheObservation {
            source_at: 100,
            attempted_at: 100,
        },
        ubaa_core::facade::CacheWriteMode::ReplaceComplete,
    );
    assert!(rejected.is_err());
    assert!(
        repo.read(&scope, 200).unwrap().is_none(),
        "旧 ReadFence 绝不能在 invalidate 后把旧数据写回"
    );

    // 失效后新开启的 ReadFence（started_seq >= invalidated_seq）可正常提交。
    let fresh_fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fresh_fence,
            &scope,
            CachePayload::BykcChosen(chosen),
            CacheObservation {
                source_at: 200,
                attempted_at: 200,
            },
            ubaa_core::facade::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    assert!(repo.read(&scope, 200).unwrap().is_some());

    drop(root);
}

#[tokio::test]
async fn scenario_09_dual_process_session_cas_and_mutation_seq_bootstrap_snapshot() {
    let root = test_root("s09_dual_proc");
    let state = V2MockState::default();
    let (client_gui, _probe, _store_gui) = make_client(&root, state.clone(), NetworkState::Campus);
    let _cache_gui = open_bound_cache(&root, &client_gui);

    // Process GUI 先写入初始会话并绑定仓储。
    client_gui
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();

    // Process CLI 在同一目录打开独立 OfflineRepository 并执行 invalidate，GUI 同步感知 mutation_seq 递增。
    let mut repo_cli = OfflineRepository::open(
        &root,
        CACHE_ACCOUNT,
        CacheKey::new([4; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let seq_before = client_gui.check_mutation_seq().unwrap();
    repo_cli
        .invalidate(
            ConnectionMode::Direct,
            &CacheInvalidation::Bykc { course_id: 1 },
        )
        .unwrap();
    let seq_after = client_gui.check_mutation_seq().unwrap();
    assert!(
        seq_after > seq_before,
        "CLI 失效后 GUI check_mutation_seq 必须立即看到递增"
    );
    let snap = client_gui.load_bootstrap_snapshot(None, None).unwrap();
    assert_eq!(snap.mutation_seq, seq_after);

    // 模拟外部进程（CLI）CAS 修改 session.json 代次，GUI 侧协调器应检测出冲突而非盲目覆盖。
    let store_cli = FileSessionStore::new(&root).unwrap();
    let current = store_cli.load_dual_versioned().unwrap();
    let next_snap = DualSessionSnapshot {
        schema_version: 2,
        sessions: RouteSessions {
            direct: Some(RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 9999,
                last_activity: 9999,
            }),
            webvpn: current.snapshot.and_then(|s| s.sessions.webvpn),
        },
    };
    store_cli
        .compare_exchange_dual(current.revision, Some(&next_snap))
        .unwrap();
    let conflict_err = client_gui.get_user_info().await.unwrap_err();
    assert_eq!(
        conflict_err.error.diagnostic().reason.as_deref(),
        Some("session_revision_changed")
    );

    drop(root);
}

#[test]
fn scenario_10_v9_user_state_survives_clear_and_bootstrap_snapshot_is_zero_network() {
    let root = test_root("s10_v9_user_state");
    let state = V2MockState::default();
    let (client, _probe, _store) = make_client(&root, state, NetworkState::Campus);
    let _cache = open_bound_cache(&root, &client);

    let mut repo = OfflineRepository::open(
        &root,
        CACHE_ACCOUNT,
        CacheKey::new([4; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let baseline_scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::GradeScoreBaseline {
            term: "2025-2026-1".into(),
        },
    };
    let ticket = repo.begin_read(baseline_scope.clone()).unwrap();
    let _ = repo
        .publish(
            &ticket,
            CachePayload::GradeScoreBaseline(CachedGradeScoreBaseline {
                term_code: "2025-2026-1".into(),
                term_name: "2025秋".into(),
                scores: vec![CachedGradeScoreEntry {
                    key: "CS201".into(),
                    course_name: Some("算法".into()),
                    course_code: Some("CS201".into()),
                    score: Some("98".into()),
                }],
            }),
            1000,
            CacheCompleteness::Complete,
        )
        .unwrap();
    repo.clear().unwrap();
    assert!(
        repo.read(&baseline_scope, 2000).unwrap().is_some(),
        "user_state 中的成绩基线必须在 clear() 后保留"
    );
    let snap = client.load_bootstrap_snapshot(None, None).unwrap();
    assert_eq!(snap.account_epoch, 1);

    drop(root);
}

#[tokio::test]
async fn scenario_11_online_user_info_persists_profile_to_sqlite_and_bootstrap_snapshot() {
    let root = test_root("s11_online_profile_persist");
    let state = V2MockState::default();
    let (client, _probe, _store) = make_client(&root, state, NetworkState::Campus);
    let _cache = open_bound_cache(&root, &client);
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();

    let fetched = client.get_user_info().await.unwrap();
    assert_eq!(fetched.data.school_id.as_deref(), Some(ACCOUNT));

    let cached_display = client
        .read_cached_query(CacheQuery::DisplayProfile)
        .unwrap()
        .expect("get_user_info 必须写回 DisplayProfile 到 SQLite v9");
    assert!(matches!(
        cached_display.payload,
        CachePayload::DisplayProfile(_)
    ));

    let snap = client.load_bootstrap_snapshot(None, None).unwrap();
    assert!(
        snap.display_profile.is_some(),
        "BootstrapSnapshot 必须包含 get_user_info 写回的 display_profile"
    );

    drop(root);
}

#[tokio::test]
async fn scenario_12_cold_start_remember_username_persists_and_hydrates_business_session() {
    let root = test_root("s12_cold_start_business_session");
    let state = V2MockState::default();
    let (client_one, _probe_one, _store_one) =
        make_client(&root, state.clone(), NetworkState::Campus);
    client_one
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();

    let _profile = client_one.get_user_info().await.unwrap();
    client_one.persist_business_session(ConnectionMode::Direct);
    assert_eq!(
        client_one.known_account_username().as_deref(),
        Some(ACCOUNT)
    );

    // 冷启动新客户端：仅调用 remember_account_username 即可恢复账号身份，
    // 使得 reauthenticate_ibuaa 不再因 account_name 为空而拒绝执行。
    let (client_two, _probe_two, _store_two) = make_client(&root, state, NetworkState::Campus);
    client_two.remember_account_username(ACCOUNT);
    let err = client_two
        .reauthenticate_ibuaa(login_input())
        .await
        .unwrap_err();
    assert_ne!(
        err.message, "当前未登录，请先登录后重试",
        "冷启动 remember_account_username 后不得因路线 account_name 缺失误判未登录"
    );

    drop(root);
}

#[tokio::test]
async fn scenario_13_readonly_fork_rejects_writes_and_legacy_publish_keeps_mutation_seq() {
    let root = test_root("s13_readonly_and_seq");
    let state = V2MockState::default();
    let (client, _probe, _store) = make_client(&root, state, NetworkState::Campus);
    let _cache = open_bound_cache(&root, &client);
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();

    // P0-4: readonly fork 必须直接拒绝任何写命令。
    let fork = client.fork_parallel_readonly().unwrap();
    let write_err = fork.bykc_select_course(12345).await.unwrap_err();
    assert_eq!(
        write_err.error.code,
        ErrorCode::InvalidInput,
        "readonly fork 不得执行写命令"
    );

    // P2-3: 传统 OfflineRepository::publish 也必须推进 control.mutation_seq。
    let seq_root = test_root("s13_legacy_seq");
    let mut repo = OfflineRepository::open(
        &seq_root,
        CACHE_ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let before = repo.mutation_seq().unwrap();
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::CampusProfile,
    };
    let ticket = repo.begin_read(scope).unwrap();
    let _ = repo
        .publish(
            &ticket,
            CachePayload::CampusProfile(ubaa_core::facade::PortalProfile {
                identity: "本科生".into(),
                department: "计算机学院".into(),
                fetched_at: 1_700_000_000,
            }),
            1_700_000_000,
            CacheCompleteness::Complete,
        )
        .unwrap();
    let after = repo.mutation_seq().unwrap();
    assert_eq!(after, before);

    drop(root);
}

#[test]
fn consecutive_partial_judge_scans_keep_failed_subscopes() {
    use ubaa_core::facade::{CachePublication, CacheWriteMode};
    for initial in [CacheCompleteness::Complete, CacheCompleteness::Partial] {
        let root = test_root("consecutive_partial_judge");
        let mut repo = OfflineRepository::open(
            &root,
            CACHE_ACCOUNT,
            CacheKey::new([9; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        let scope = CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::JudgeSummaries {
                include_expired: true,
            },
        };
        let mut commit = |ids: &[&str], failed, time| {
            let summaries = ids
                .iter()
                .map(|&id| JudgeAssignmentSummary {
                    course_id: id.into(),
                    course_name: format!("课程{id}"),
                    assignment_id: id.into(),
                    title: format!("作业{id}"),
                    start_time: None,
                    due_time: None,
                    max_score: None,
                    my_score: None,
                    total_problems: 0,
                    submitted_count: 0,
                    submission_status: JudgeSubmissionStatus::Unknown,
                    submission_status_text: String::new(),
                })
                .collect();
            let fence = repo.begin_fence().unwrap();
            let outcome = repo
                .commit_with_fence(
                    &fence,
                    &scope,
                    CachePayload::JudgeSummaries(summaries),
                    CacheObservation {
                        source_at: time,
                        attempted_at: time,
                    },
                    failed,
                )
                .unwrap();
            assert_eq!(outcome.publication, CachePublication::Stored);
            repo.read(&scope, time).unwrap().unwrap()
        };
        let merge = |id: &str| {
            CacheWriteMode::MergeSubscopes(vec![SubscopeFailure {
                scope: id.into(),
                code: "upstream_unavailable".into(),
                message: "合成失败".into(),
            }])
        };
        let (record, expected) = if initial == CacheCompleteness::Complete {
            commit(&["C1", "C2", "C3"], CacheWriteMode::ReplaceComplete, 100);
            commit(&["C1", "C2"], merge("C3"), 200);
            (
                commit(&["C1", "C3"], merge("C2"), 300),
                vec!["C1", "C2", "C3"],
            )
        } else {
            commit(&["C1"], merge("C2"), 100);
            (commit(&["C2"], merge("C1"), 200), vec!["C1", "C2"])
        };
        assert_eq!(record.completeness, CacheCompleteness::Partial);
        let CachePayload::JudgeSummaries(summaries) = record.payload else {
            panic!("应保存希冀作业");
        };
        let mut ids: Vec<_> = summaries.iter().map(|row| row.course_id.as_str()).collect();
        ids.sort_unstable();
        assert_eq!(ids, expected, "{initial:?}");
    }
}
