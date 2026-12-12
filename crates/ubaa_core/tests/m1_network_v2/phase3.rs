use super::*;
use std::sync::atomic::AtomicUsize;
use ubaa_core::facade::testing::{HttpRequest, HttpResponse, HttpTransport, from_webvpn_url};
use ubaa_core::facade::{
    BykcSignRequest, CgyyReservationSelection, CgyyReservationSubmitRequest,
    EvaluationSubmitCoursesRequest, EvaluationSubmitTarget, LibBookCancelRequest,
    LibBookReserveRequest, ReadonlyFeature, RouteResolution, RoutedError, SpocSubmitAction,
    UbaaClient, YgdkClockinSubmitRequest, YgdkPhotoUpload, YgdkSubmitTarget, bhpan::BhpanTransfer,
};

fn assignment() -> SpocSubmitAction {
    SpocSubmitAction {
        assignment_id: "fixture-assignment".into(),
        course_id: "fixture-course".into(),
        allowed_extensions: vec!["txt".into()],
        max_submissions: None,
        due_time: None,
        late_submission_deadline: None,
    }
}

fn reservation() -> CgyyReservationSubmitRequest {
    let mut req = CgyyReservationSubmitRequest::default();
    req.venue_site_id = 4;
    req.reservation_date = "2099-05-01".into();
    req.selections = vec![CgyyReservationSelection {
        space_id: 10,
        time_id: 101,
        venue_space_group_id: Some(7),
    }];
    req.phone = "10000000000".into();
    req.theme = "测试主题".into();
    req.purpose_type = 1;
    req.joiner_num = 1;
    req.activity_content = "合成讨论".into();
    req.joiners = "合成成员".into();
    req
}

async fn preflight(client: &UbaaClient, entry: &str) -> Result<RouteResolution, RoutedError> {
    match entry {
        "cgyy_cancel" => client
            .preflight_cgyy_cancel(&CgyyCancelOrderRequest { order_id: 77 })
            .await
            .map(|r| r.resolution),
        "cgyy_reservation" => client
            .preflight_cgyy_reservation(&reservation())
            .await
            .map(|r| r.resolution),
        "libbook_reserve" => client
            .preflight_libbook_reserve(&LibBookReserveRequest {
                area_id: "4".into(),
                seat_id: "7".into(),
                day: "2099-05-01".into(),
                segment: "101".into(),
                start_time: "09:00".into(),
                end_time: "10:00".into(),
            })
            .await
            .map(|r| r.resolution),
        "libbook_cancel" => client
            .preflight_libbook_cancel(&LibBookCancelRequest {
                booking_id: "7".into(),
                page: 1,
                limit: 10,
            })
            .await
            .map(|r| r.resolution),
        "bykc" => client
            .preflight_bykc_sign_course(&BykcSignRequest {
                course_id: 4,
                lat: None,
                lng: None,
                sign_type: BykcSignRequest::SIGN_IN,
            })
            .await
            .map(|r| r.resolution),
        "signin" => client
            .preflight_signin_perform("4")
            .await
            .map(|r| r.resolution),
        "ygdk" => client
            .preflight_ygdk_submit(&YgdkClockinSubmitRequest {
                target: YgdkSubmitTarget {
                    classify_id: 7,
                    item_id: 2,
                },
                start_time: "2026-04-01 08:00".into(),
                end_time: "2026-04-01 09:00".into(),
                place: Some("操场".into()),
                share_to_square: false,
                photo: YgdkPhotoUpload {
                    bytes: b"JPEG".to_vec(),
                    file_name: "p.jpg".into(),
                    mime_type: "image/jpeg".into(),
                },
            })
            .await
            .map(|r| r.resolution),
        "evaluation" => client
            .preflight_evaluation_submit_courses(&EvaluationSubmitCoursesRequest {
                targets: vec![EvaluationSubmitTarget {
                    rwid: "1".into(),
                    wjid: "2".into(),
                    kcdm: "3".into(),
                    bpdm: None,
                }],
            })
            .await
            .map(|r| r.resolution),
        "spoc" => client
            .prepare_spoc_submit_assignment(
                &assignment(),
                std::path::Path::new("notes.txt"),
                "notes.txt",
                BhpanTransfer::new(),
            )
            .await
            .map(|r| r.resolution),
        "library_renew" => client
            .preflight_library_loan_renew("7")
            .await
            .map(|r| r.resolution),
        "hangzhou_sites" => client.hangzhou_cgyy_sites().await.map(|r| r.resolution),
        "hangzhou_orders" => client
            .hangzhou_cgyy_orders(1, 10)
            .await
            .map(|r| r.resolution),
        _ => unreachable!(),
    }
}

#[tokio::test]
async fn all_preflights_and_hangzhou_reads_enter_l1_when_session_is_missing() {
    for entry in [
        "cgyy_cancel",
        "cgyy_reservation",
        "libbook_reserve",
        "libbook_cancel",
        "bykc",
        "signin",
        "ygdk",
        "evaluation",
        "spoc",
        "library_renew",
        "hangzhou_sites",
        "hangzhou_orders",
    ] {
        let root = test_root(entry);
        let state = V2MockState::default();
        let (client, _, _) = make_client(&root, state.clone(), NetworkState::Campus);
        client.enable_interactive_l0b();
        client.remember_account_username(ACCOUNT);
        let mut events = client.subscribe_events();
        let recover = async {
            while let Some(event) = events.recv().await {
                if let CoreEvent::RequestL0bCredential { request_id } = event {
                    assert!(client.supply_l0b_credential(
                        request_id,
                        Zeroizing::new("fixture-password".into())
                    ));
                    return;
                }
            }
        };
        let (result, ()) = tokio::time::timeout(Duration::from_secs(2), async {
            tokio::join!(Box::pin(preflight(&client, entry)), recover)
        })
        .await
        .unwrap_or_else(|_| panic!("{entry} 未进入 L1/L0b 认证"));
        assert_eq!(state.sso_posts.load(Ordering::SeqCst), 1, "{entry}");
        assert_eq!(
            result.as_ref().map(|r| r.mode).ok().or_else(|| {
                result
                    .err()
                    .and_then(|err| err.resolution)
                    .map(|route| route.mode)
            }),
            Some(ConnectionMode::Direct),
            "{entry}"
        );
    }
}

struct SpocReplay {
    parent: support::RouteAwareMockTransport,
    spoc_calls: Arc<AtomicUsize>,
}

#[async_trait::async_trait]
impl HttpTransport for SpocReplay {
    async fn execute(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        let url = from_webvpn_url(&request.url).unwrap();
        if url.starts_with("https://spoc.buaa.edu.cn/") {
            self.spoc_calls.fetch_add(1, Ordering::SeqCst);
            if self.parent.route == ConnectionMode::Direct
                && !self.parent.state.direct_valid.load(Ordering::SeqCst)
            {
                return Ok(HttpResponse::new(401, request.url, Vec::new()));
            }
        }
        self.parent.execute(request).await
    }
}

#[tokio::test]
async fn spoc_command_reclaims_transfer_after_l1_and_webvpn_switch() {
    for fallback in [false, true] {
        let root = test_root("spoc_replay");
        let state = V2MockState::default();
        let direct_calls = Arc::new(AtomicUsize::new(0));
        let vpn_calls = Arc::new(AtomicUsize::new(0));
        let transport = |route, spoc_calls| SpocReplay {
            parent: support::RouteAwareMockTransport {
                route,
                state: state.clone(),
            },
            spoc_calls,
        };
        let client = ubaa_core::facade::testing::with_routing_in_config_directory(
            transport(ConnectionMode::Direct, Arc::clone(&direct_calls)),
            transport(ConnectionMode::WebVpn, Arc::clone(&vpn_calls)),
            &root,
            support::SwitchableProbe::new(NetworkState::Campus),
        )
        .unwrap();
        client.enable_interactive_l0b();
        client.remember_account_username(ACCOUNT);
        client
            .login_required_route(ConnectionMode::Direct, login_input())
            .await
            .unwrap();
        if fallback {
            client
                .login_required_route(ConnectionMode::WebVpn, login_input())
                .await
                .unwrap();
            state.direct_zero_byte_fail.store(true, Ordering::SeqCst);
        } else {
            state.direct_valid.store(false, Ordering::SeqCst);
        }
        let mut events = client.subscribe_events();
        let recover = async {
            if !fallback {
                while let Some(event) = events.recv().await {
                    if let CoreEvent::RequestL0bCredential { request_id } = event {
                        assert!(client.supply_l0b_credential(
                            request_id,
                            Zeroizing::new("fixture-password".into())
                        ));
                        break;
                    }
                }
            }
        };
        let (result, ()) = tokio::time::timeout(Duration::from_secs(2), async {
            tokio::join!(
                client.spoc_submit_assignment(
                    assignment(),
                    root.join("notes.txt"),
                    "notes.txt".into(),
                    BhpanTransfer::new(),
                ),
                recover
            )
        })
        .await
        .unwrap();
        let error = result.unwrap_err();
        assert_eq!(
            error.resolution.unwrap().mode,
            if fallback {
                ConnectionMode::WebVpn
            } else {
                ConnectionMode::Direct
            }
        );
        assert_eq!(
            direct_calls.load(Ordering::SeqCst),
            if fallback { 1 } else { 2 }
        );
        assert_eq!(vpn_calls.load(Ordering::SeqCst), usize::from(fallback));
    }
}

#[tokio::test]
async fn off_campus_preflight_can_recover_through_webvpn() {
    let root = test_root("preflight_vpn");
    let state = V2MockState::default();
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::OffCampus);
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        client
            .login_required_route(mode, login_input())
            .await
            .unwrap();
    }
    state.direct_zero_byte_fail.store(true, Ordering::SeqCst);
    let result = client
        .preflight_cgyy_cancel(&CgyyCancelOrderRequest { order_id: 77 })
        .await
        .unwrap();
    assert_eq!(result.resolution.mode, ConnectionMode::WebVpn);
    assert_eq!(
        client
            .resolve_route_for_feature(ReadonlyFeature::Cgyy)
            .await
            .mode,
        ConnectionMode::WebVpn
    );
}

#[tokio::test]
async fn judge_scan_reuses_detail_from_current_index_even_on_forced_refresh() {
    let root = test_root("judge_inline_detail");
    let state = V2MockState::default();
    state.judge_inline_detail.store(true, Ordering::SeqCst);
    let (client, _probe, _store) = make_client(&root, state.clone(), NetworkState::Campus);
    let _cache = open_bound_cache(&root, &client);
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();

    let result = client.scan_judge(true, true).await.unwrap();
    assert_eq!(result.data.summaries.len(), 4);
    assert_eq!(state.judge_detail_fetches.load(Ordering::SeqCst), 3);
    let first = result
        .data
        .summaries
        .iter()
        .find(|item| item.assignment_id == "1")
        .unwrap();
    assert_eq!(first.start_time.as_deref(), Some("2088-01-01 00:00:00"));

    let cached = client.scan_judge(true, false).await.unwrap();
    assert_eq!(cached.data.summaries, result.data.summaries);
    assert_eq!(state.judge_detail_fetches.load(Ordering::SeqCst), 3);
}

#[tokio::test]
async fn judge_detail_finishes_between_scan_chunks() {
    let root = test_root("judge_chunk_lock");
    let state = V2MockState::default();
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::Campus);
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();
    state.judge_assignment_count.store(5, Ordering::SeqCst);
    let first_entered = Arc::new(Notify::new());
    let first_release = Arc::new(Notify::new());
    let last_entered = Arc::new(Notify::new());
    let last_release = Arc::new(Notify::new());
    *state.judge_first_detail_delay.lock().unwrap() =
        Some((Arc::clone(&first_entered), Arc::clone(&first_release)));
    *state.judge_last_detail_delay.lock().unwrap() =
        Some((Arc::clone(&last_entered), Arc::clone(&last_release)));
    let client = Arc::new(client);
    let scan_client = Arc::clone(&client);
    let scan = tokio::spawn(async move { scan_client.scan_judge(true, true).await });
    tokio::time::timeout(Duration::from_secs(2), first_entered.notified())
        .await
        .unwrap();
    let mut detail = std::pin::pin!(client.judge_assignment("101", "2"));
    std::future::poll_fn(|cx| {
        assert!(std::future::Future::poll(detail.as_mut(), cx).is_pending());
        std::task::Poll::Ready(())
    })
    .await;
    first_release.notify_one();
    let result = tokio::time::timeout(Duration::from_secs(2), detail)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(result.data.assignment_id, "2");
    tokio::time::timeout(Duration::from_secs(2), last_entered.notified())
        .await
        .unwrap();
    last_release.notify_one();
    assert_eq!(scan.await.unwrap().unwrap().data.summaries.len(), 5);
}

#[tokio::test]
async fn network_change_to_campus_clears_remembered_webvpn_route() {
    let root = test_root("network_to_campus");
    let state = V2MockState::default();
    let (client, probe, _) = make_client(&root, state.clone(), NetworkState::OffCampus);
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        client
            .login_required_route(route, login_input())
            .await
            .unwrap();
    }
    state.direct_zero_byte_fail.store(true, Ordering::SeqCst);
    assert_eq!(
        client.cgyy_orders(1, 10).await.unwrap().resolution.mode,
        ConnectionMode::WebVpn
    );
    assert_eq!(
        client
            .resolve_route_for_feature(ReadonlyFeature::Cgyy)
            .await
            .mode,
        ConnectionMode::WebVpn
    );

    state.direct_zero_byte_fail.store(false, Ordering::SeqCst);
    probe.set(NetworkState::Campus);
    std::thread::scope(|scope| {
        scope.spawn(|| client.on_network_changed()).join().unwrap();
    });
    tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            let resolution = client
                .resolve_route_for_feature(ReadonlyFeature::Cgyy)
                .await;
            if resolution.diagnostic.network == NetworkState::Campus {
                assert_eq!(resolution.mode, ConnectionMode::Direct);
                break;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    probe.set(NetworkState::OffCampus);
    client.on_network_changed();
    tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            let resolution = client
                .resolve_route_for_feature(ReadonlyFeature::Cgyy)
                .await;
            if resolution.diagnostic.network == NetworkState::OffCampus {
                assert_eq!(resolution.mode, ConnectionMode::Direct);
                break;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
}

#[path = "spoc_submit.rs"]
mod spoc_submit;

fn spoc_preflight(path: &str, url: &str) -> HttpResponse {
    let body = match path {
        "spocnewht/cas" => {
            let mut response = HttpResponse::new(302, url.to_owned(), Vec::new());
            response.headers.insert(
                "Location".into(),
                vec![url.replace("spocnewht/cas", "spocnew/cas?token=fixture")],
            );
            return response;
        }
        "spocnewht/sys/casLogin" => r#"{"code":200,"content":{"jsdm":"01"}}"#,
        "spocnewht/inco/ht/queryOne" => r#"{"code":200,"content":{"mrxq":"term"}}"#,
        "spocnewht/jxkj/queryKclb" => {
            r#"{"code":200,"content":[{"kcid":"fixture-course","kcmc":"合成课","jw_kcdm":"FIX0000001"}]}"#
        }
        "spocnewht/inco/ht/queryListByPage" => {
            r#"{"code":200,"content":{"list":[{"zyid":"fixture-assignment","zymc":"练习","sskcid":"fixture-course"}]}}"#
        }
        "spocnewht/kczy/queryKczyInfoByid" => {
            r#"{"code":200,"content":{"id":"fixture-assignment","zymc":"练习","sskcid":"fixture-course","bhtjlx":"5","zylx":"1","xzwjlx":".txt"}}"#
        }
        _ => panic!("意外的 SPOC 请求"),
    };
    HttpResponse::new(200, url.to_owned(), body.as_bytes().to_vec())
}

struct SpocConnectFailure {
    fail_at_submit: bool,
    parent: support::RouteAwareMockTransport,
    chunks: Arc<AtomicUsize>,
    merges: Arc<AtomicUsize>,
    vpn_calls: Arc<AtomicUsize>,
}

#[async_trait::async_trait]
impl HttpTransport for SpocConnectFailure {
    async fn execute(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        let url = from_webvpn_url(&request.url).unwrap();
        let Some(path) = url.strip_prefix("https://spoc.buaa.edu.cn/") else {
            return self.parent.execute(request).await;
        };
        if self.parent.route == ConnectionMode::WebVpn {
            self.vpn_calls.fetch_add(1, Ordering::SeqCst);
        }
        let body = match path.split('?').next().unwrap() {
            "spocnewht/kczy/queryXsSubmitKczyInfo" => {
                assert_eq!(
                    self.merges.load(Ordering::SeqCst),
                    0,
                    "最终提交未发出，不回查"
                );
                r#"{"code":200,"content":null}"#
            }
            "inco-filesystem/fileManagerSystem/uploadFile" => r#"{"mc":false,"data":null}"#,
            "inco-filesystem/fileManagerSystem/mergeFile" => {
                self.merges.fetch_add(1, Ordering::SeqCst);
                if !self.fail_at_submit {
                    return Err(ubaa_core::facade::testing::zero_byte_connect_error(
                        "合成合并建连失败",
                    ));
                }
                r#"{"id":"file"}"#
            }
            "spocnewht/kczy/submitKcz2" => {
                return Err(ubaa_core::facade::testing::zero_byte_connect_error(
                    "合成提交建连失败",
                ));
            }
            path => return Ok(spoc_preflight(path, &request.url)),
        };
        Ok(HttpResponse::new(
            200,
            request.url,
            body.as_bytes().to_vec(),
        ))
    }

    async fn upload(
        &self,
        request: HttpRequest,
        body: Option<ubaa_core::facade::testing::HttpFileRange>,
        observer: Arc<dyn ubaa_core::facade::testing::HttpTransferObserver>,
    ) -> ubaa_core::facade::Result<HttpResponse> {
        assert!(request.url.ends_with("/uploadFile"));
        observer.check()?;
        observer.advance(body.unwrap().length);
        self.chunks.fetch_add(1, Ordering::SeqCst);
        Ok(HttpResponse::new(
            200,
            request.url,
            br#"{"mc":false,"data":null}"#.to_vec(),
        ))
    }
}

#[tokio::test]
async fn spoc_merge_zero_byte_failure_after_chunk_never_replays_command() {
    check_zero_byte_after_chunk(false).await;
}

#[tokio::test]
async fn spoc_submit_zero_byte_failure_after_merge_neither_replays_nor_reads_back() {
    check_zero_byte_after_chunk(true).await;
}

async fn check_zero_byte_after_chunk(fail_at_submit: bool) {
    let root = test_root("spoc_merge_boundary");
    let state = V2MockState::default();
    let chunks = Arc::new(AtomicUsize::new(0));
    let merges = Arc::new(AtomicUsize::new(0));
    let vpn_calls = Arc::new(AtomicUsize::new(0));
    let transport = |route| SpocConnectFailure {
        fail_at_submit,
        parent: support::RouteAwareMockTransport {
            route,
            state: state.clone(),
        },
        chunks: chunks.clone(),
        merges: merges.clone(),
        vpn_calls: vpn_calls.clone(),
    };
    let client = ubaa_core::facade::testing::with_routing_in_config_directory(
        transport(ConnectionMode::Direct),
        transport(ConnectionMode::WebVpn),
        &root,
        support::SwitchableProbe::new(NetworkState::OffCampus),
    )
    .unwrap();
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        client
            .login_required_route(route, login_input())
            .await
            .unwrap();
    }
    let path = root.join("notes.txt");
    std::fs::write(&path, "fixture").unwrap();
    let error = client
        .spoc_submit_assignment(assignment(), path, "notes.txt".into(), BhpanTransfer::new())
        .await
        .unwrap_err();
    assert_eq!(error.error.code, ErrorCode::NetworkError);
    assert_eq!(merges.load(Ordering::SeqCst), 1);
    assert_eq!(chunks.load(Ordering::SeqCst), 1);
    assert_eq!(vpn_calls.load(Ordering::SeqCst), 0);
    assert_eq!(error.resolution.unwrap().mode, ConnectionMode::Direct);
}

#[test]
fn consecutive_partial_judge_scans_keep_failed_subscopes() {
    use ubaa_core::facade::{
        CacheCompleteness, CacheKey, CacheLimits, CacheObservation, CachePayload, CachePublication,
        CacheQuery, CacheScope, CacheWriteMode, ConnectionMode, JudgeAssignmentSummary,
        JudgeSubmissionStatus, OfflineRepository, SubscopeFailure,
    };
    for initial in [CacheCompleteness::Complete, CacheCompleteness::Partial] {
        let root = super::test_root("consecutive_partial_judge");
        let mut repo = OfflineRepository::open(
            &root,
            super::CACHE_ACCOUNT,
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
                &["C1", "C2", "C3"][..],
            )
        } else {
            commit(&["C1"], merge("C2"), 100);
            (commit(&["C2"], merge("C1"), 200), &["C1", "C2"][..])
        };
        assert_eq!(record.completeness, CacheCompleteness::Partial);
        let CachePayload::JudgeSummaries(summaries) = record.payload else {
            panic!("应保存希冀作业");
        };
        let mut ids: Vec<_> = summaries.iter().map(|r| r.course_id.as_str()).collect();
        ids.sort_unstable();
        assert_eq!(ids, expected, "{initial:?}");
    }
}
