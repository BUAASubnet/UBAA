//! 走宿主使用的单阶段命令，在秒传命中后观察最终提交和原路回查。
use super::*;
use std::sync::Mutex;
use ubaa_core::facade::testing::HttpMethod;
use ubaa_core::facade::{
    CacheWriteMode, CoreEventReceiver, SpocAssignmentDetail, SpocAssignments, UbaaError,
};

const OLD: &str = r#"{"code":200,"content":{"scwjid":"file","tjzt":"1","ytjcs":"1","tjsj":"2026-01-02 10:00:00"}}"#;
const EMPTY: &str = r#"{"code":200,"content":null}"#;

#[derive(Clone, Copy)]
enum Case {
    Blocked,
    NotSent,
    Oversize,
    SameFile,
    MissingPreviousId,
    NewCount,
    NewTime,
    NotSubmitted,
    Rejected,
    NoRecord,
}

#[derive(Default)]
struct Trace {
    sent: Vec<ConnectionMode>,
    checks: Vec<ConnectionMode>,
}

struct SubmitTransport {
    parent: support::RouteAwareMockTransport,
    case: Case,
    trace: Arc<Mutex<Trace>>,
}

#[async_trait::async_trait]
impl HttpTransport for SubmitTransport {
    async fn execute(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        let url = from_webvpn_url(&request.url).unwrap();
        let Some(path) = url.strip_prefix("https://spoc.buaa.edu.cn/") else {
            return self.parent.execute(request).await;
        };
        let route = self.parent.route;
        let mut trace = self.trace.lock().unwrap();
        let body = match path.split('?').next().unwrap() {
            "inco-filesystem/fileManagerSystem/uploadFile" => r#"{"mc":true,"data":{"id":"file"}}"#,
            "inco-filesystem/fileManagerSystem/queryFileById" => r#"{"wjysmc":"notes.txt"}"#,
            "spocnewht/kczy/submitKcz2" => {
                assert_eq!(request.method, HttpMethod::Post);
                if matches!(self.case, Case::NotSent) && route == ConnectionMode::Direct {
                    return Err(ubaa_core::facade::testing::zero_byte_connect_error(
                        "合成建连失败",
                    ));
                }
                trace.sent.push(route);
                match self.case {
                    Case::Blocked => "<html><body><h1>请在校园网环境下访问</h1></body></html>",
                    Case::Oversize => return Err(UbaaError::upstream_changed("合成响应超限")),
                    Case::Rejected => r#"{"code":1,"msg":"提交已关闭"}"#,
                    Case::SameFile | Case::MissingPreviousId | Case::NewTime | Case::NewCount => {
                        return Err(UbaaError::new(
                            ErrorCode::Timeout,
                            ubaa_core::facade::ErrorKind::Network,
                            true,
                            "合成发后超时",
                        ));
                    }
                    Case::NotSent | Case::NoRecord | Case::NotSubmitted => {
                        r#"{"code":200,"msg":"操作成功"}"#
                    }
                }
            }
            "spocnewht/kczy/queryXsSubmitKczyInfo" if trace.sent.is_empty() => {
                if matches!(self.case, Case::MissingPreviousId) {
                    r#"{"code":200,"content":{"tjzt":"已提交","tjsj":"2026-09-01 08:00:00"}}"#
                } else if matches!(self.case, Case::SameFile | Case::NewTime | Case::NewCount) {
                    OLD
                } else {
                    EMPTY
                }
            }
            "spocnewht/kczy/queryXsSubmitKczyInfo" => {
                assert_eq!(request.method, HttpMethod::Get);
                trace.checks.push(route);
                match self.case {
                    Case::SameFile | Case::NotSent => OLD,
                    Case::MissingPreviousId => {
                        r#"{"code":200,"content":{"tjzt":"已提交","tjsj":"2026-09-01 08:00:00","scwjid":"file"}}"#
                    }
                    Case::NotSubmitted => {
                        r#"{"code":200,"content":{"scwjid":"file","tjzt":"未提交"}}"#
                    }
                    Case::NewCount => {
                        r#"{"code":200,"content":{"scwjid":"file","tjzt":"已做","ytjcs":"2"}}"#
                    }
                    Case::NewTime => {
                        r#"{"code":200,"content":{"scwjid":"file","tjzt":"1","tjsj":"2026-01-02 10:05:00"}}"#
                    }
                    Case::Blocked | Case::Oversize | Case::Rejected | Case::NoRecord => EMPTY,
                }
            }
            path => return Ok(spoc_preflight(path, &request.url)),
        };
        Ok(HttpResponse::new(
            200,
            request.url,
            body.as_bytes().to_vec(),
        ))
    }
}

fn cache_entries() -> [(CacheScope, CachePayload); 2] {
    let term = "term".to_owned();
    let assignment_id = assignment().assignment_id;
    let route = ConnectionMode::Direct;
    [
        (
            CacheScope {
                route,
                query: CacheQuery::SpocTerm { term: term.clone() },
            },
            CachePayload::SpocAssignments(SpocAssignments {
                term_code: term,
                ..Default::default()
            }),
        ),
        (
            CacheScope {
                route,
                query: CacheQuery::SpocDetail {
                    assignment_id: assignment_id.clone(),
                },
            },
            CachePayload::SpocDetail(Box::new(SpocAssignmentDetail {
                assignment_id,
                ..Default::default()
            })),
        ),
    ]
}

fn seed_cache(root: &std::path::Path) -> (OfflineRepository, CacheObservation) {
    let mut repo = OfflineRepository::open(
        root,
        CACHE_ACCOUNT,
        CacheKey::new([4; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let observation = CacheObservation {
        source_at: 100,
        attempted_at: 100,
    };
    for (scope, payload) in cache_entries() {
        let fence = repo.begin_fence().unwrap();
        let _ = repo
            .commit_with_fence(
                &fence,
                &scope,
                payload,
                observation,
                CacheWriteMode::ReplaceComplete,
            )
            .unwrap();
        assert!(repo.read(&scope, 100).unwrap().is_some());
    }
    (repo, observation)
}

fn spoc_notifications(mut events: CoreEventReceiver) -> Vec<(bool, Option<u64>)> {
    let mut notifications = Vec::new();
    while let Some(event) = events.try_recv() {
        match event {
            CoreEvent::ResourceNeedsRefresh {
                resource,
                mutation_seq,
            } if resource == "spoc" => notifications.push((false, mutation_seq)),
            CoreEvent::ResourceUpdated {
                resource,
                mutation_seq,
                ..
            } if resource == "spoc" => notifications.push((true, Some(mutation_seq))),
            CoreEvent::ResourceNeedsRefresh { .. }
            | CoreEvent::ResourceUpdated { .. }
            | CoreEvent::RequestL0bCredential { .. }
            | CoreEvent::AuthNeedsInteraction { .. }
            | CoreEvent::ScheduleImportProgress { .. }
            | CoreEvent::SessionChanged { .. } => {}
        }
    }
    notifications
}

async fn check_submit(case: Case, prepared: bool) {
    let root = test_root("spoc_final_post");
    let state = V2MockState::default();
    let trace = Arc::new(Mutex::new(Trace::default()));
    let transport = |route| SubmitTransport {
        parent: support::RouteAwareMockTransport {
            route,
            state: state.clone(),
        },
        case,
        trace: trace.clone(),
    };
    let client = ubaa_core::facade::testing::with_routing_in_config_directory(
        transport(ConnectionMode::Direct),
        transport(ConnectionMode::WebVpn),
        &root,
        support::SwitchableProbe::new(NetworkState::Campus),
    )
    .unwrap();
    let _cache = open_bound_cache(&root, &client);
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        client
            .login_required_route(route, login_input())
            .await
            .unwrap();
    }
    let (mut repo, observation) = seed_cache(&root);
    let fence = repo.begin_fence().unwrap();
    let before = client.check_mutation_seq().unwrap();
    let events = client.subscribe_events();
    let path = root.join("notes.txt");
    std::fs::write(&path, "fixture").unwrap();
    let transfer = BhpanTransfer::new();
    let result = if prepared {
        let intent = client
            .prepare_spoc_submit_assignment(&assignment(), &path, "notes.txt", transfer)
            .await
            .unwrap();
        client.confirm_spoc_submit_assignment(intent.data).await
    } else {
        client
            .spoc_submit_assignment(assignment(), path, "notes.txt".into(), transfer)
            .await
    };
    let trace = trace.lock().unwrap();
    let route = if matches!(case, Case::NotSent) {
        ConnectionMode::WebVpn
    } else {
        ConnectionMode::Direct
    };
    assert_eq!(trace.sent, [route]);
    let after = client.check_mutation_seq().unwrap();
    if matches!(case, Case::Rejected) {
        assert_eq!(trace.checks, []);
        assert_eq!(result.unwrap_err().error.code, ErrorCode::BusinessRejected);
        assert_eq!(after, before);
        return;
    }
    assert_eq!(trace.checks, [route]);
    let success = matches!(case, Case::NotSent | Case::NewTime | Case::NewCount);
    if success {
        assert_eq!(result.unwrap().data.file_id, "file");
    } else {
        let error = result.unwrap_err().error;
        assert_eq!(error.code, ErrorCode::OutcomeUnknown);
        assert!(!error.retryable);
    }
    assert_eq!(after, before + 1);
    assert_eq!(spoc_notifications(events), [(success, Some(after))]);
    for (scope, payload) in cache_entries() {
        assert!(repo.read(&scope, 100).unwrap().is_none());
        assert!(
            repo.commit_with_fence(
                &fence,
                &scope,
                payload,
                observation,
                CacheWriteMode::ReplaceComplete
            )
            .is_err()
        );
    }
}

#[tokio::test]
async fn instant_upload_campus_response_never_replays_submit() {
    check_submit(Case::Blocked, false).await;
}
#[tokio::test]
async fn oversized_submit_response_requires_readback() {
    check_submit(Case::Oversize, false).await;
}
#[tokio::test]
async fn unchanged_previous_file_is_not_a_new_receipt() {
    check_submit(Case::SameFile, false).await;
}
#[tokio::test]
async fn filling_in_missing_previous_file_id_is_not_a_new_receipt() {
    check_submit(Case::MissingPreviousId, false).await;
}
#[tokio::test]
async fn newer_record_for_the_same_file_confirms_submission() {
    check_submit(Case::NewCount, false).await;
    check_submit(Case::NewTime, false).await;
}
#[tokio::test]
async fn matching_file_with_unsubmitted_status_is_not_success() {
    check_submit(Case::NotSubmitted, false).await;
}
#[tokio::test]
async fn unknown_invalidates_list_and_detail() {
    check_submit(Case::NoRecord, false).await;
}
#[tokio::test]
async fn prepared_unknown_invalidates_list_and_detail() {
    check_submit(Case::NoRecord, true).await;
}
#[tokio::test]
async fn explicit_rejection_preserves_cache() {
    check_submit(Case::Rejected, false).await;
}
#[tokio::test]
async fn zero_byte_failure_can_rebuild_before_first_send() {
    check_submit(Case::NotSent, false).await;
}
