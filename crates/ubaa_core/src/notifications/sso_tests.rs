use crate::{
    cache::{
        CacheCompleteness, GradeBaselineDegree, GradeScoreBaseline, GradeScoreEntry,
        SubscopeFailure,
    },
    domain::{ConnectionMode, JudgeAssignmentSummary, SpocAssignmentSummary, SpocAssignments},
    facade::{
        JudgeScanOutcome, NetworkState, SpocScanOutcome,
        testing::{HttpMethod, TestProbe, from_webvpn_url},
    },
};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};

use super::*;
#[path = "sso_auth_tests.rs"]
mod auth_tests;

fn sso_grant() -> SsoPollGrant {
    serde_json::from_value(serde_json::json!({
        "enabled":true,"username":"synthetic","password":"fixture",
        "grades_enabled":true,"coursework_enabled":true,"allow_ocr":true,
        "campus_preference":"auto","seed_grade_baselines":[]
    }))
    .unwrap()
}

#[tokio::test]
async fn 独立会话跨轮复用且密码变更立即抛弃旧会话() {
    use crate::session::SessionSnapshot;
    let (root, paths, mut g) = setup();
    g.mail = None;
    g.sso = Some(sso_grant());
    fs::write(paths.session_file(), b"foreground").unwrap();
    let db = paths.notifications_db();
    let fake = Fake {
        sso: Some(Box::new(move |options, _, _| {
            assert!(options.mode == RuntimeMode::BackgroundIsolated);
            assert!(!options.enable_ibuaa && options.route_pin.is_none());
            let db = Connection::open(&db).unwrap();
            db.busy_timeout(Duration::ZERO).unwrap();
            db.execute_batch("BEGIN IMMEDIATE; ROLLBACK;").unwrap();
            assert!(options.sessions.allows_background_isolated());
            assert_eq!(options.sessions.revision()?, 0);
            assert!(options.sessions.compare_exchange(
                0,
                Some(&SessionSnapshot {
                    revision: 42,
                    direct: Some(crate::session::RouteSessionSnapshot {
                        cookies: vec![crate::session::StoredCookie {
                            name: "synthetic".into(),
                            value: "synthetic-notification-cookie".into(),
                            domain: "example.test".into(),
                            host_only: true,
                            path: "/".into(),
                            secure: true,
                            expires_at: None,
                            created_at: NOW / 1000,
                            max_age: None
                        }],
                        authenticated_at: NOW / 1000,
                        last_activity: NOW / 1000,
                    }),
                    ..Default::default()
                })
            )?);
            Ok(())
        })),
        ..Default::default()
    };
    poll(&root, &g, NOW, &fake).await;
    let raw: Vec<u8> = Connection::open(paths.notifications_db())
        .unwrap()
        .query_row(
            "SELECT state_blob FROM poll_state WHERE source='sso_session'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    let cipher = crate::crypto::AccountKey::from_bytes(*g.notifications_db_key)
        .derive_cipher(crate::crypto::KeyDomain::Notifications);
    assert!(
        cipher
            .open(
                format!("{}\0poll_state\0sso_session", g.account_id).as_bytes(),
                &raw
            )
            .is_ok()
    );
    assert!(
        !raw.windows(b"synthetic-notification-cookie".len())
            .any(|b| b == b"synthetic-notification-cookie")
    );
    let reuse = Fake {
        sso: Some(Box::new(|options, _, _| {
            let loaded = options.sessions.load()?;
            assert_eq!(loaded.revision, 42);
            assert_eq!(
                loaded.direct.unwrap().cookies[0].value,
                "synthetic-notification-cookie"
            );
            Ok(())
        })),
        ..Default::default()
    };
    poll(&root, &g, NOW + 1, &reuse).await;
    g.sso.as_mut().unwrap().password = zeroize::Zeroizing::new("other".into());
    poll(&root, &g, NOW + 2, &fake).await;
    assert_eq!(fs::read(paths.session_file()).unwrap(), b"foreground");
    assert!(!paths.user_db().exists() && !paths.cache_db().exists());
}

#[derive(Clone, Copy)]
enum Page {
    Image,
    Unsupported,
    Rejected,
    Dynamic,
    Forbidden,
}
#[derive(Clone)]
pub(super) struct Cas {
    page: Page,
    images: Arc<AtomicUsize>,
    posts: Arc<AtomicUsize>,
}
impl Cas {
    fn new(page: Page) -> Self {
        Self {
            page,
            images: Arc::default(),
            posts: Arc::default(),
        }
    }
    pub(super) fn client(&self, options: ClientOptions) -> crate::error::Result<UbaaClient> {
        let cas = self.clone();
        let transport = FnTransport(move |request: HttpRequest| {
            let url = url::Url::parse(&from_webvpn_url(&request.url).unwrap()).unwrap();
            let extra = match (cas.page, request.method) {
                (Page::Dynamic, HttpMethod::Post) | (Page::Image, _) => {
                    "<script>config.captcha = { type: 'image', id: 'synthetic-id' }</script>"
                }
                (Page::Unsupported, _) => {
                    "<script>config.captcha = { type: 'slider', id: 'synthetic-id' }</script>"
                }
                _ => "",
            };
            let page = format!(
                r#"<form id="fm1"><input type="hidden" name="execution" value="synthetic-execution"></form>{extra}"#
            );
            let (status, body) = match (request.method, url.path()) {
                (HttpMethod::Get, "/login") if matches!(cas.page, Page::Forbidden) => (429, vec![]),
                (HttpMethod::Get, "/login") => (200, page.into_bytes()),
                (HttpMethod::Get, "/captcha") => {
                    cas.images.fetch_add(1, Ordering::Relaxed);
                    (
                        200,
                        include_bytes!("../../../../fixtures/auth/captcha_synthetic.png").to_vec(),
                    )
                }
                (HttpMethod::Post, "/login") => {
                    cas.posts.fetch_add(1, Ordering::Relaxed);
                    (
                        401,
                        format!(r#"{page}<div id="errorDiv"><p>用户名或密码错误。</p></div>"#)
                            .into_bytes(),
                    )
                }
                _ => panic!("登录未完成时不应发出业务请求"),
            };
            Ok(HttpResponse::new(status, request.url, body))
        });
        let client = UbaaClient::with_test_options(
            transport.clone(),
            transport,
            TestProbe::Fixed(NetworkState::OffCampus),
            options,
        )?;
        #[cfg(feature = "test-support")]
        let client = {
            let mut client = client;
            crate::facade::testing::set_captcha_recognizer(&mut client, |_| Some("a2b3c4".into()));
            client
        };
        Ok(client)
    }
}

fn state(root: &Path, g: &NotificationGrant) -> sso::SsoState {
    Store::new(root, g, None)
        .unwrap()
        .snapshot()
        .unwrap()
        .state
        .sso
}

#[tokio::test]
async fn 任一侧禁用识别时遇码不取图不提交不熔断() {
    for (ffi, grant) in [(false, true), (true, false)] {
        let (root, _, mut g) = setup();
        g.mail = None;
        g.sso = Some(SsoPollGrant {
            allow_ocr: grant,
            ..sso_grant()
        });
        let cas = Cas::new(Page::Image);
        let fake = Fake {
            cas: Some(cas.clone()),
            ..Default::default()
        };
        let result = BackgroundPollRunner::new(&root)
            .poll_with(&g, None, NOW, Duration::from_secs(5), ffi, &fake)
            .await
            .unwrap();
        assert_eq!(result.deliveries, Vec::<Delivery>::new());
        let auth = state(&root, &g).auth.unwrap();
        assert_eq!(auth.circuit_open_until_ms, None);
        assert_eq!(auth.next_retry_after_ms, 0);
        assert_eq!(
            cas.posts.load(Ordering::Relaxed) + cas.images.load(Ordering::Relaxed),
            0
        );
    }
}

#[tokio::test]
async fn 密码拒绝未知页面和识别耗尽均熔断一天只提醒一次且换密码立即恢复() {
    for page in [
        Page::Rejected,
        Page::Forbidden,
        Page::Unsupported,
        #[cfg(feature = "ocr")]
        Page::Image,
    ] {
        let (root, _, mut g) = setup();
        g.mail = None;
        g.sso = Some(sso_grant());
        let cas = Cas::new(page);
        let fake = Fake {
            cas: Some(cas.clone()),
            ..Default::default()
        };
        let result = poll(&root, &g, NOW, &fake).await;
        assert_eq!(result.deliveries.len(), 1);
        let notice = &result.deliveries[0];
        assert_eq!(notice.title, "后台成绩与作业刷新已暂停");
        assert_eq!(notice.body, "请打开 UBAA 核验学校账号登录状态");
        assert_eq!(
            notice.deep_link,
            format!(
                "ubaa://open?target=home&owner={}&generation=2&forceRefresh=true",
                g.account_id
            )
        );
        assert_eq!(notice.channel, "campus_updates");
        if matches!(page, Page::Rejected) {
            assert_eq!(cas.posts.load(Ordering::Relaxed), 1);
        }
        if matches!(page, Page::Image) {
            assert_eq!(cas.images.load(Ordering::Relaxed), 3);
        }
        ack(&root, &g, &result);
        let end = NOW + 86_400_000;
        assert_eq!(
            state(&root, &g).auth.unwrap().circuit_open_until_ms,
            Some(end)
        );
        assert_eq!(
            poll(&root, &g, end - 1, &Fake::default()).await.deliveries,
            Vec::<Delivery>::new()
        );
        assert_eq!(
            poll(&root, &g, end, &fake).await.deliveries,
            Vec::<Delivery>::new()
        );
        g.sso.as_mut().unwrap().password = zeroize::Zeroizing::new("updated".into());
        let success = Fake {
            sso: Some(Box::new(|opts, _, _| {
                assert_eq!(opts.sessions.revision()?, 0);
                Ok(())
            })),
            ..Default::default()
        };
        poll(&root, &g, end + 1, &success).await;
        assert!(
            state(&root, &g)
                .auth
                .unwrap()
                .circuit_open_until_ms
                .is_none()
        );
    }
}

#[tokio::test]
async fn 瞬时失败指数退避含确定性抖动且成功清零() {
    let (root, _, mut g) = setup();
    g.mail = None;
    g.sso = Some(sso_grant());
    let fail = Fake {
        sso: Some(Box::new(|_, _, _| Err(UbaaError::network_error("超时")))),
        ..Default::default()
    };
    let (other, _, _) = setup();
    poll(&other, &g, NOW, &fail).await;
    let mut now = NOW;
    for mins in [15, 30, 60, 120, 120] {
        assert_eq!(
            poll(&root, &g, now, &fail).await.deliveries,
            Vec::<Delivery>::new()
        );
        let retry = state(&root, &g).auth.unwrap().next_retry_after_ms;
        if now == NOW {
            assert_eq!(retry, state(&other, &g).auth.unwrap().next_retry_after_ms);
        }
        let jitter = retry - now - mins * 60_000;
        assert!((0..30_000).contains(&jitter));
        assert_eq!(
            poll(&root, &g, retry - 1, &Fake::default())
                .await
                .deliveries,
            Vec::<Delivery>::new()
        );
        now = retry;
    }
    let empty = Fake {
        sso: Some(Box::new(|_, _, _| Ok(()))),
        ..Default::default()
    };
    poll(&root, &g, now, &empty).await;
    assert_eq!(
        state(&root, &g)
            .auth
            .unwrap()
            .consecutive_transient_failures,
        5
    );
    poll(&root, &g, now, &grades("初值")).await;
    let auth = state(&root, &g).auth.unwrap();
    assert_eq!(
        (
            auth.next_retry_after_ms,
            auth.consecutive_transient_failures
        ),
        (0, 0)
    );
}

fn baseline(score: &str) -> GradeScoreBaseline {
    GradeScoreBaseline {
        term_code: "2026-2027-1".into(),
        term_name: "秋".into(),
        scores: vec![GradeScoreEntry {
            key: "code:demo".into(),
            course_name: Some("合成课程".into()),
            course_code: Some("demo".into()),
            score: Some(score.into()),
        }],
    }
}
fn grades(score: &'static str) -> Fake {
    Fake {
        sso: Some(Box::new(move |_, _, out| {
            out.grades = Some(sso::Grades {
                degree: GradeBaselineDegree::Undergraduate,
                route: ConnectionMode::WebVpn,
                terms: vec![baseline(score)],
            });
            Ok(())
        })),
        ..Default::default()
    }
}

#[tokio::test]
async fn 成绩种子脱敏与前台仅消费一次且密钥错误不丢事件() {
    let (root, paths, mut g) = setup();
    g.mail = None;
    let user = crate::sync::UserDb::open(
        &root,
        g.account_id.as_str(),
        &crate::crypto::AccountKey::from_bytes([9; 32]),
    )
    .unwrap();
    let save = |b| {
        user.compare_and_update_grade_baseline(
            ConnectionMode::Direct,
            b,
            GradeBaselineDegree::Undergraduate,
        )
        .unwrap()
    };
    save(baseline("初值"));
    g.sso = Some(SsoPollGrant {
        seed_grade_baselines: user.list_grade_baselines().unwrap(),
        ..sso_grant()
    });
    let consume = |key| consume_background_grade_events(&root, &g.account_id, key, &user);
    assert_eq!(
        consume(&g.notifications_db_key).unwrap(),
        Vec::<crate::facade::GradeScoreNotice>::new()
    );
    assert!(!paths.notifications_db().exists());
    let result = poll(&root, &g, NOW, &grades("更新分数")).await;
    assert_eq!(result.deliveries.len(), 1);
    let notice = &result.deliveries[0];
    assert_eq!(notice.channel, "campus_updates");
    assert_eq!(notice.redacted_body, "有新出成绩，点击查看");
    assert_eq!(
        notice.deep_link,
        format!(
            "ubaa://open?target=feature&feature=grades&owner={}&generation=2&forceRefresh=true",
            g.account_id
        )
    );
    for secret in ["初值", "更新分数", "合成课程"] {
        assert!(!serde_json::to_string(notice).unwrap().contains(secret));
        assert!(
            !fs::read(paths.notifications_db())
                .unwrap()
                .windows(secret.len())
                .any(|v| v == secret.as_bytes())
        );
    }
    ack(&root, &g, &result);
    assert!(consume(&[11; 32]).is_err());
    let notices = consume(&g.notifications_db_key).unwrap();
    assert_eq!(notices.len(), 1);
    assert_eq!(notices[0].changes[0].new_score.as_deref(), Some("更新分数"));
    assert_eq!(
        consume(&g.notifications_db_key).unwrap(),
        Vec::<crate::facade::GradeScoreNotice>::new()
    );
    assert!(save(baseline("更新分数")).notice.is_none());
    assert_eq!(
        poll(&root, &g, NOW + 1, &grades("更新分数"))
            .await
            .deliveries,
        Vec::<Delivery>::new()
    );
    poll(&root, &g, NOW + 2, &grades("第三次")).await;
    save(baseline("前台更新"));
    assert_eq!(
        consume(&g.notifications_db_key).unwrap(),
        Vec::<crate::facade::GradeScoreNotice>::new()
    );
    assert_eq!(
        user.list_grade_baselines().unwrap(),
        [SeededGradeBaseline {
            degree: GradeBaselineDegree::Undergraduate,
            baseline: baseline("前台更新")
        }]
    );
}

fn coursework(spoc_complete: bool, judge_complete: bool, failed: bool, n: usize) -> Fake {
    Fake {
        sso: Some(Box::new(move |_, _, out| {
            out.spoc = Some(SpocScanOutcome {
                complete: spoc_complete,
                selected_term: None,
                data: SpocAssignments {
                    assignments: (0..n)
                        .map(|id| SpocAssignmentSummary {
                            assignment_id: id.to_string(),
                            ..Default::default()
                        })
                        .collect(),
                    ..Default::default()
                },
            });
            out.judge = Some(JudgeScanOutcome {
                completeness: if judge_complete {
                    CacheCompleteness::Complete
                } else {
                    CacheCompleteness::Partial
                },
                failed_subscopes: if failed {
                    vec![SubscopeFailure {
                        scope: "fixture".into(),
                        code: "failed".into(),
                        message: String::new(),
                    }]
                } else {
                    vec![]
                },
                summaries: (0..n)
                    .map(|id| JudgeAssignmentSummary {
                        course_id: "demo".into(),
                        assignment_id: id.to_string(),
                        ..Default::default()
                    })
                    .collect(),
            });
            Ok(())
        })),
        ..Default::default()
    }
}

#[tokio::test]
async fn 各来源独立拒绝残页与失败子项且仅完整新作业按数量合并() {
    let (root, _, mut g) = setup();
    g.mail = None;
    g.sso = Some(sso_grant());
    assert_eq!(
        poll(&root, &g, NOW, &grades("旧分数")).await.deliveries,
        Vec::<Delivery>::new()
    );
    assert_eq!(
        poll(&root, &g, NOW, &coursework(true, true, false, 1))
            .await
            .deliveries,
        Vec::<Delivery>::new()
    );
    for (spoc, judge, failed, count, expected, feature) in [
        (false, false, false, 3, 0, ""),
        (true, true, true, 3, 2, "spoc"),
        (false, true, false, 3, 2, "judge"),
        (true, false, false, 6, 1, "spoc"),
        (true, true, false, 6, 1, "judge"),
        (true, true, false, 1, 0, ""),
        (true, true, false, 6, 0, ""),
    ] {
        let result = poll(&root, &g, NOW, &coursework(spoc, judge, failed, count)).await;
        assert_eq!(result.deliveries.len(), expected);
        for notice in &result.deliveries {
            assert_eq!(notice.redacted_body, "有新作业动态，点击查看");
            assert_eq!(
                notice.deep_link,
                format!(
                    "ubaa://open?target=feature&feature={feature}&owner={}&generation=2&forceRefresh=true",
                    g.account_id
                )
            );
            if expected == 1 {
                assert_eq!(notice.title, "收到 3 项新作业");
            }
        }
        ack(&root, &g, &result);
    }
}

#[tokio::test]
async fn 研究生跨学期变化与系统通知一起提交且前台失败可重新消费() {
    use crate::{crypto::AccountKey, sync::UserDb};
    let (root, paths, mut g) = setup();
    g.mail = None;
    g.sso = Some(sso_grant());
    let observe = |score: &'static str| Fake {
        sso: Some(Box::new(move |_, _, out| {
            out.grades = Some(sso::Grades {
                degree: GradeBaselineDegree::Graduate,
                route: ConnectionMode::Direct,
                terms: ["20261", "20262"]
                    .map(|term| GradeScoreBaseline {
                        term_code: term.into(),
                        ..baseline(score)
                    })
                    .to_vec(),
            });
            Ok(())
        })),
        ..Default::default()
    };
    assert_eq!(
        poll(&root, &g, NOW, &observe("初值")).await.deliveries,
        Vec::<Delivery>::new()
    );
    let db = Connection::open(paths.notifications_db()).unwrap();
    db.execute_batch("CREATE TRIGGER fail_delivery BEFORE INSERT ON pending_deliveries BEGIN SELECT RAISE(ABORT,'fail'); END;").unwrap();
    assert!(
        BackgroundPollRunner::new(&root)
            .poll_with(
                &g,
                None,
                NOW + 1,
                Duration::from_secs(5),
                true,
                &observe("变化")
            )
            .await
            .is_err()
    );
    let pending = || {
        db.query_row(
            "SELECT count(*) FROM pending_foreground_events WHERE source='grades' AND consumed=0",
            [],
            |row| row.get::<_, i64>(0),
        )
        .unwrap()
    };
    assert_eq!(pending(), 0);
    db.execute_batch("DROP TRIGGER fail_delivery").unwrap();
    assert_eq!(
        poll(&root, &g, NOW + 2, &observe("变化"))
            .await
            .deliveries
            .len(),
        1
    );
    let user = UserDb::from_paths(&paths, &AccountKey::from_bytes([9; 32])).unwrap();
    let consume = |db: &UserDb| {
        consume_background_grade_events(&root, &g.account_id, &g.notifications_db_key, db)
    };
    let guard = AccountFence::new(1);
    guard.revoke();
    assert!(consume(&user.clone().with_account_fence(guard)).is_err());
    assert_eq!(pending(), 2);
    let notices = consume(&user).unwrap();
    assert_eq!(
        notices
            .iter()
            .map(|v| v.term_code.as_str())
            .collect::<Vec<_>>(),
        ["20261", "20262"]
    );
    assert_eq!(pending(), 0);
    let saved = user.list_grade_baselines().unwrap();
    assert_eq!(saved.len(), 2);
    for b in saved {
        assert!(
            user.compare_and_update_grade_baseline(ConnectionMode::WebVpn, b.baseline, b.degree)
                .unwrap()
                .notice
                .is_none()
        );
    }
}

#[tokio::test]
async fn 禁用识别时提交密码后才出现验证码也要熔断一天() {
    let (root, _, mut g) = setup();
    g.mail = None;
    g.sso = Some(SsoPollGrant {
        allow_ocr: false,
        username: " synthetic ".into(),
        ..sso_grant()
    });
    let cas = Cas::new(Page::Dynamic);
    let fake = Fake {
        cas: Some(cas.clone()),
        ..Default::default()
    };
    let result = poll(&root, &g, NOW, &fake).await;
    assert_eq!(cas.posts.load(Ordering::Relaxed), 1);
    assert_eq!(cas.images.load(Ordering::Relaxed), 0);
    assert_eq!(result.deliveries.len(), 1);
    ack(&root, &g, &result);
    assert_eq!(
        state(&root, &g).auth.unwrap().circuit_open_until_ms,
        Some(NOW + 86_400_000)
    );
    g.sso.as_mut().unwrap().username = "synthetic".into();
    poll(&root, &g, NOW + 86_399_999, &Fake::default()).await;
}

#[tokio::test]
async fn 登录拒绝熔断后空轮询不重置暂停提醒() {
    use crate::error::{AuthReason, ErrorCode, ErrorKind};
    let errors = [
        AuthReason::RedirectInvalid,
        AuthReason::IdentityResponseInvalid,
        AuthReason::IdentityMismatch,
        AuthReason::CaptchaExpired,
        AuthReason::LoginPageInvalid,
        AuthReason::VerificationIncomplete,
    ]
    .map(|r| UbaaError::authentication_required("合成拒绝").with_auth_reason(r));
    for e in errors.into_iter().chain([UbaaError::new(
        ErrorCode::PasswordRiskConfirmationFailed,
        ErrorKind::Authentication,
        false,
        "合成拒绝",
    )]) {
        let (root, _, mut g) = setup();
        g.mail = None;
        g.sso = Some(sso_grant());
        let fail = Fake {
            sso: Some(Box::new(move |_, _, _| Err(e.clone()))),
            ..Default::default()
        };
        let result = poll(&root, &g, NOW, &fail).await;
        assert_eq!(result.deliveries.len(), 1);
        ack(&root, &g, &result);
        let empty = Fake {
            sso: Some(Box::new(|_, _, _| Ok(()))),
            ..Default::default()
        };
        let end = NOW + 86_400_000;
        poll(&root, &g, end, &empty).await;
        assert_eq!(
            poll(&root, &g, end + 1, &fail).await.deliveries,
            Vec::<Delivery>::new()
        );
        assert_eq!(
            state(&root, &g).auth.unwrap().circuit_open_until_ms,
            Some(end + 1 + 86_400_000)
        );
    }
}

#[tokio::test]
async fn 希冀超时不阻止下一轮读取成绩() {
    let (root, _, mut g) = setup();
    g.mail = None;
    g.sso = Some(sso_grant());
    let partial = Fake {
        sso: Some(Box::new(|_, _, out| {
            out.grades = Some(sso::Grades {
                degree: GradeBaselineDegree::Undergraduate,
                route: ConnectionMode::Direct,
                terms: vec![baseline("初值")],
            });
            Err(UbaaError::network_error("希冀超时"))
        })),
        ..Default::default()
    };
    poll(&root, &g, NOW, &partial).await;
    assert_eq!(
        poll(&root, &g, NOW + 1, &grades("更新"))
            .await
            .deliveries
            .len(),
        1
    );
}

#[tokio::test]
async fn 首轮失败不持久化空成绩基线() {
    let (root, _, mut g) = setup();
    g.mail = None;
    g.sso = Some(sso_grant());
    let fail = Fake {
        sso: Some(Box::new(|_, _, _| Err(UbaaError::network_error("离线")))),
        ..Default::default()
    };
    poll(&root, &g, NOW, &fail).await;
    assert!(state(&root, &g).grades.is_none());
    let now = state(&root, &g).auth.unwrap().next_retry_after_ms;
    let seeds = &mut g.sso.as_mut().unwrap().seed_grade_baselines;
    seeds.push(SeededGradeBaseline {
        degree: GradeBaselineDegree::Graduate,
        baseline: baseline("研究生"),
    });
    seeds.push(SeededGradeBaseline {
        degree: GradeBaselineDegree::Undergraduate,
        baseline: baseline("本科"),
    });
    seeds.push(SeededGradeBaseline {
        degree: GradeBaselineDegree::Undergraduate,
        baseline: GradeScoreBaseline {
            term_code: "无效".into(),
            ..baseline("忽略")
        },
    });
    assert_eq!(
        poll(&root, &g, now, &grades("本科")).await.deliveries,
        Vec::<Delivery>::new()
    );
    assert_eq!(state(&root, &g).grades.unwrap().len(), 2);
    let changed = poll(&root, &g, now + 1, &grades("新成绩")).await;
    assert_eq!(changed.deliveries.len(), 1);
    ack(&root, &g, &changed);
    assert_eq!(
        poll(&root, &g, now + 2, &grades("新成绩")).await.deliveries,
        Vec::<Delivery>::new()
    );
    let next = |score| GradeScoreBaseline {
        term_code: "2026-2027-2".into(),
        ..baseline(score)
    };
    g.sso
        .as_mut()
        .unwrap()
        .seed_grade_baselines
        .push(SeededGradeBaseline {
            degree: GradeBaselineDegree::Undergraduate,
            baseline: next("春季初值"),
        });
    let spring = Fake {
        sso: Some(Box::new(move |_, _, out| {
            out.grades = Some(sso::Grades {
                degree: GradeBaselineDegree::Undergraduate,
                route: ConnectionMode::Direct,
                terms: vec![next("春季更新")],
            });
            Ok(())
        })),
        ..Default::default()
    };
    assert_eq!(poll(&root, &g, now + 3, &spring).await.deliveries.len(), 1);
    assert_eq!(state(&root, &g).grades.unwrap().len(), 3);
}

#[test]
fn 成绩授权按学段和学期传递() {
    let (root, _, g) = setup();
    let user = crate::sync::UserDb::open(
        &root,
        g.account_id.as_str(),
        &crate::crypto::AccountKey::from_bytes([9; 32]),
    )
    .unwrap();
    for degree in [
        GradeBaselineDegree::Graduate,
        GradeBaselineDegree::Undergraduate,
    ] {
        user.compare_and_update_grade_baseline(ConnectionMode::Direct, baseline("80"), degree)
            .unwrap();
    }
    let seeds = user.list_grade_baselines().unwrap();
    let mut grant = sso_grant();
    grant.seed_grade_baselines = seeds;
    let json = serde_json::to_value(&grant).unwrap();
    let expected = serde_json::json!({"term_code":"2026-2027-1","term_name":"秋","scores":[{"key":"code:demo","course_name":"合成课程","course_code":"demo","score":"80"}]});
    assert_eq!(
        json["seed_grade_baselines"],
        serde_json::json!([
            {"degree":"graduate","baseline":expected},
            {"degree":"undergraduate","baseline":expected}
        ])
    );
    assert_eq!(
        serde_json::from_value::<SsoPollGrant>(json)
            .unwrap()
            .seed_grade_baselines,
        grant.seed_grade_baselines
    );
}

#[tokio::test]
async fn 安静时段结束只补一条成绩并按作业来源合并() {
    let (root, _, mut g) = setup();
    g.mail = None;
    g.sso = Some(sso_grant());
    g.dnd_enabled = true;
    let end = chrono::DateTime::parse_from_rfc3339("2027-01-03T07:30:00+08:00")
        .unwrap()
        .timestamp_millis();
    for score in ["初值", "第一次", "第二次"] {
        assert_eq!(
            poll(&root, &g, end - 1, &grades(score)).await.deliveries,
            Vec::<Delivery>::new()
        );
    }
    for n in 0..3 {
        assert_eq!(
            poll(&root, &g, end - 1, &coursework(true, true, false, n))
                .await
                .deliveries,
            Vec::<Delivery>::new()
        );
    }
    let result = poll(&root, &g, end, &coursework(true, true, false, 3)).await;
    assert_eq!(result.deliveries.len(), 3);
    assert_eq!(
        result
            .deliveries
            .iter()
            .filter(|d| d.title == "成绩更新")
            .count(),
        1
    );
    for feature in ["judge", "spoc"] {
        assert!(
            result
                .deliveries
                .iter()
                .any(|d| d.title == "收到 3 项新作业" && d.deep_link.contains(feature))
        );
    }
    let retry = poll(&root, &g, end + 1, &grades("第二次")).await;
    assert_eq!(result.deliveries, retry.deliveries);
}

#[tokio::test]
async fn 切换学期后首次静默且切回时复用原学期作业水位() {
    let (root, _, mut g) = setup();
    g.mail = None;
    g.sso = Some(sso_grant());
    for (term, n, count) in [("秋", 1, 0), ("春", 3, 0), ("秋", 2, 1), ("春", 3, 0)] {
        let fake = Fake {
            sso: Some(Box::new(move |_, _, out| {
                out.spoc = Some(SpocScanOutcome {
                    complete: true,
                    selected_term: None,
                    data: SpocAssignments {
                        term_code: term.into(),
                        assignments: (0..n)
                            .map(|id| SpocAssignmentSummary {
                                assignment_id: id.to_string(),
                                ..Default::default()
                            })
                            .collect(),
                        ..Default::default()
                    },
                });
                Ok(())
            })),
            ..Default::default()
        };
        let result = poll(&root, &g, NOW, &fake).await;
        assert_eq!(result.deliveries.len(), count);
        ack(&root, &g, &result);
    }
}

#[tokio::test]
async fn 前台合并成绩等待用户库时仍持有授权锁() {
    let (root, paths, mut g) = setup();
    g.mail = None;
    g.sso = Some(sso_grant());
    poll(&root, &g, NOW, &grades("初值")).await;
    poll(&root, &g, NOW + 1, &grades("更新")).await;
    let user =
        crate::sync::UserDb::from_paths(&paths, &crate::crypto::AccountKey::from_bytes([9; 32]))
            .unwrap();
    let lock = fs::File::options()
        .read(true)
        .write(true)
        .open(paths.notification_grant_lock())
        .unwrap();
    let held = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let observed = held.clone();
    user.on_busy(move |_| {
        observed.store(
            matches!(lock.try_lock(), Err(fs::TryLockError::WouldBlock)),
            Ordering::Relaxed,
        );
        false
    });
    let writer = Connection::open(paths.user_db()).unwrap();
    writer.execute_batch("BEGIN IMMEDIATE").unwrap();
    let consume =
        || consume_background_grade_events(&root, &g.account_id, &g.notifications_db_key, &user);
    assert!(consume().is_err());
    assert!(held.load(Ordering::Relaxed));
    writer.execute_batch("ROLLBACK").unwrap();
    assert_eq!(consume().unwrap().len(), 1);
    revoke_notification_storage(&root, &g.account_id).unwrap();
    assert!(!paths.notifications_db().exists());
}
