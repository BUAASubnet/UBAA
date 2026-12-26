use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use super::{
    AuthHostPolicy, CachingGatewayProbe, GatewayProbe, NetworkState, from_webvpn_url,
    is_allowed_auth_host, resolve_redirect,
};
use crate::domain::ConnectionMode;
use crate::error::ErrorCode;
use crate::ports::HttpResponse;

#[test]
fn auth_host_policy_accepts_only_verified_sso_uc_and_gateway_hosts() {
    let policy = AuthHostPolicy::default();
    assert!(policy.allows("sso.buaa.edu.cn"));
    assert!(policy.allows("uc.buaa.edu.cn"));
    assert!(policy.allows("d.buaa.edu.cn"));
    assert!(!policy.allows("evil.example.invalid"));
    assert!(is_allowed_auth_host("https://sso.buaa.edu.cn/login"));
    assert!(is_allowed_auth_host("http://sso.buaa.edu.cn/login"));
    assert!(!is_allowed_auth_host("ftp://sso.buaa.edu.cn/login"));
    assert!(!is_allowed_auth_host("https://d.buaa.edu.cn/login"));
    assert!(!is_allowed_auth_host("https://evil.example.invalid/login"));
}

#[test]
fn sso_location检测保持相对地址和网关还原语义() {
    let mut response = HttpResponse::new(302, "https://app.buaa.edu.cn/login", Vec::new());
    response.headers.insert(
        "LOCATION".into(),
        vec!["https://SSO.BUAA.EDU.CN/login".into()],
    );
    assert!(super::response_location_targets_sso(&response));

    response.final_url = "https://app.buaa.edu.cn/path/".into();
    response.headers.clear();
    response
        .headers
        .insert("Location".into(), vec!["../login".into()]);
    assert!(!super::response_location_targets_sso(&response));
}

#[test]
fn sso_认证判定拒绝用户信息非法端口和伪造主机() {
    assert!(super::is_sso_url("https://sso.buaa.edu.cn/login"));
    for url in [
        "https://user@sso.buaa.edu.cn/login",
        "https://sso.buaa.edu.cn:8443/login",
        "https://sso.buaa.edu.cn.evil.example/login",
    ] {
        assert!(!super::is_sso_url(url), "不应误判 SSO 地址：{url}");
    }
}

#[test]
fn redirects_resolve_absolute_protocol_relative_root_and_path_relative_locations() {
    let current = "https://sso.buaa.edu.cn/cas/login/step";
    let cases = [
        (
            "https://uc.buaa.edu.cn/landing",
            "https://uc.buaa.edu.cn/landing",
        ),
        ("//uc.buaa.edu.cn/landing", "https://uc.buaa.edu.cn/landing"),
        ("/landing", "https://sso.buaa.edu.cn/landing"),
        ("next", "https://sso.buaa.edu.cn/cas/login/next"),
    ];

    for (location, expected) in cases {
        assert_eq!(
            resolve_redirect(current, location, ConnectionMode::Direct).unwrap(),
            expected
        );
    }
}

#[test]
fn webvpn_absolute_redirects_are_converted_but_gateway_relative_redirects_stay_gateway() {
    let direct = resolve_redirect(
        "https://d.buaa.edu.cn/https/fixture/sso/login",
        "https://uc.buaa.edu.cn/landing",
        ConnectionMode::WebVpn,
    )
    .unwrap();
    assert!(direct.starts_with("https://d.buaa.edu.cn/https/"));
    assert_eq!(
        from_webvpn_url(&direct).unwrap(),
        "https://uc.buaa.edu.cn/landing"
    );

    let relative = resolve_redirect(
        "https://d.buaa.edu.cn/https/fixture/sso/login",
        "/landing",
        ConnectionMode::WebVpn,
    )
    .unwrap();
    assert_eq!(relative, "https://d.buaa.edu.cn/landing");
}

#[test]
fn redirects_to_unverified_hosts_are_rejected_in_both_modes() {
    assert!(
        resolve_redirect(
            "https://sso.buaa.edu.cn/login",
            "https://evil.example.invalid/login",
            ConnectionMode::Direct,
        )
        .is_err()
    );
    assert!(
        resolve_redirect(
            "https://d.buaa.edu.cn/https/fixture/login",
            "https://evil.example.invalid/login",
            ConnectionMode::WebVpn,
        )
        .is_err()
    );
}

#[test]
fn redirects_reject_non_http_schemes_even_on_verified_hosts() {
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let error = resolve_redirect(
            "https://sso.buaa.edu.cn/login",
            "ftp://sso.buaa.edu.cn/session",
            mode,
        )
        .expect_err("authentication redirects must remain HTTP or HTTPS");

        assert_eq!(error.code, ErrorCode::PermissionDenied);
        assert_eq!(error.message, "redirect scheme is not allowed");
    }
}

#[test]
fn 休眠十秒后默认三秒网关缓存需要重新探测() {
    use crate::time::RealTimestamp;
    use std::time::{Instant, SystemTime};

    let probe = CachingGatewayProbe::with_default_ttl(());
    let mono = Instant::now();
    let wall = SystemTime::now();
    probe.state.lock().unwrap().cached = Some((
        RealTimestamp::from_parts(mono, wall),
        NetworkState::Campus,
        0,
    ));
    let awake = mono + Duration::from_millis(100);
    assert!(matches!(
        probe.begin_probe(RealTimestamp::from_parts(
            awake,
            wall + Duration::from_millis(100)
        )),
        Some(super::ProbeStep::Hit(NetworkState::Campus))
    ));
    assert!(matches!(
        probe.begin_probe(RealTimestamp::from_parts(
            awake,
            wall + Duration::from_secs(10)
        )),
        Some(super::ProbeStep::Lead(_))
    ));
}

#[test]
fn gateway_probe_cache_expires_and_reprobes() {
    #[derive(Clone)]
    struct CountingProbe {
        calls: Arc<AtomicUsize>,
    }
    impl GatewayProbe for CountingProbe {
        fn probe(&self, _budget: Duration) -> NetworkState {
            self.calls.fetch_add(1, Ordering::SeqCst);
            NetworkState::Campus
        }
    }

    let calls = Arc::new(AtomicUsize::new(0));
    let probe = CachingGatewayProbe::new(
        CountingProbe {
            calls: calls.clone(),
        },
        Duration::from_millis(20),
    );
    assert_eq!(
        probe.probe(Duration::from_millis(500)),
        NetworkState::Campus
    );
    assert_eq!(
        probe.probe(Duration::from_millis(500)),
        NetworkState::Campus
    );
    assert_eq!(calls.load(Ordering::SeqCst), 1);

    std::thread::sleep(Duration::from_millis(50));
    assert_eq!(
        probe.probe(Duration::from_millis(500)),
        NetworkState::Campus
    );
    assert_eq!(calls.load(Ordering::SeqCst), 2);
}

#[test]
fn concurrent_gateway_cache_misses_share_one_probe() {
    #[derive(Clone)]
    struct SlowCountingProbe(Arc<AtomicUsize>);

    impl GatewayProbe for SlowCountingProbe {
        fn probe(&self, _budget: Duration) -> NetworkState {
            self.0.fetch_add(1, Ordering::SeqCst);
            std::thread::sleep(Duration::from_millis(20));
            NetworkState::OffCampus
        }
    }

    let calls = Arc::new(AtomicUsize::new(0));
    let probe = Arc::new(CachingGatewayProbe::new(
        SlowCountingProbe(calls.clone()),
        Duration::from_secs(1),
    ));
    let start = Arc::new(std::sync::Barrier::new(3));
    let workers = (0..2)
        .map(|_| {
            let probe = probe.clone();
            let start = start.clone();
            std::thread::spawn(move || {
                start.wait();
                probe.probe(Duration::from_millis(500))
            })
        })
        .collect::<Vec<_>>();
    start.wait();

    for worker in workers {
        assert_eq!(
            worker.join().expect("probe worker"),
            NetworkState::OffCampus
        );
    }
    assert_eq!(calls.load(Ordering::SeqCst), 1);
}

#[test]
fn sso跳转只升级默认http端口并保留嵌套service编码() {
    let query = "service=http%3a%2f%2fbyxt.buaa.edu.cn%2fjwapp%3fx%3d%252B&x=%2b+%2526";
    for suffix in ["", ":80"] {
        let http = format!("http://sso.buaa.edu.cn{suffix}/login?{query}");
        for location in [http.clone(), super::to_webvpn_url(&http).unwrap()] {
            for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
                let actual =
                    resolve_redirect("https://uc.buaa.edu.cn/api/login", &location, mode).unwrap();
                let expected = format!("https://sso.buaa.edu.cn/login?{query}");
                assert_eq!(
                    actual,
                    if mode == ConnectionMode::WebVpn {
                        super::to_webvpn_url(&expected).unwrap()
                    } else {
                        expected
                    }
                );
            }
        }
    }
    assert!(
        resolve_redirect(
            "https://uc.buaa.edu.cn/",
            "http://sso.buaa.edu.cn:8080/login?service=http%3A%2F%2Fuc.buaa.edu.cn%2F",
            ConnectionMode::Direct,
        )
        .is_err()
    );
    let unchanged = "http://uc.buaa.edu.cn/api/login?target=http%3A%2F%2Fsso.buaa.edu.cn";
    assert_eq!(
        resolve_redirect("https://uc.buaa.edu.cn/", unchanged, ConnectionMode::Direct).unwrap(),
        unchanged
    );
}

#[test]
fn 认证跳转拒绝用户信息和非法网关端口或协议() {
    for location in [
        "https://user@sso.buaa.edu.cn/login",
        "https://sso.buaa.edu.cn:8443/login",
        "http://d.buaa.edu.cn/login",
        "https://D.BUAA.EDU.CN:8443/login",
        "https://user@D.BUAA.EDU.CN/login",
    ] {
        for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            assert!(
                resolve_redirect("https://uc.buaa.edu.cn/", location, mode).is_err(),
                "认证跳转不应接受非法 authority: {location}"
            );
        }
    }
    assert!(
        resolve_redirect(
            "https://uc.buaa.edu.cn/",
            "https://d.buaa.edu.cn/login",
            ConnectionMode::WebVpn,
        )
        .is_ok()
    );
    assert!(
        resolve_redirect(
            "https://uc.buaa.edu.cn/",
            "https://d.buaa.edu.cn/login",
            ConnectionMode::Direct,
        )
        .is_err()
    );
}

#[test]
fn 网关包装不能绕过认证目标主机和协议白名单() {
    for target in [
        "https://unknown.example.invalid/login",
        "ftp://sso.buaa.edu.cn/login",
    ] {
        let wrapped = super::to_webvpn_url(target).unwrap();
        for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            assert!(resolve_redirect("https://uc.buaa.edu.cn/", &wrapped, mode).is_err());
        }
    }
}

#[test]
fn gateway_probe_does_not_hold_cache_lock_across_slow_probe() {
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
        mpsc,
    };

    struct SequenceProbe {
        calls: AtomicUsize,
        first_entered_tx: std::sync::Mutex<Option<mpsc::Sender<()>>>,
        release_first_rx: std::sync::Mutex<Option<mpsc::Receiver<()>>>,
    }

    impl GatewayProbe for SequenceProbe {
        fn probe(&self, _budget: Duration) -> NetworkState {
            let idx = self.calls.fetch_add(1, Ordering::SeqCst);
            if idx == 0 {
                if let Some(tx) = self.first_entered_tx.lock().unwrap().take() {
                    let _ = tx.send(());
                }
                if let Some(rx) = self.release_first_rx.lock().unwrap().take() {
                    let _ = rx.recv_timeout(Duration::from_secs(2));
                }
                NetworkState::OffCampus
            } else {
                NetworkState::Campus
            }
        }
    }

    let (entered_tx, entered_rx) = mpsc::channel();
    let (release_tx, release_rx) = mpsc::channel();
    let probe = Arc::new(CachingGatewayProbe::new(
        SequenceProbe {
            calls: AtomicUsize::new(0),
            first_entered_tx: std::sync::Mutex::new(Some(entered_tx)),
            release_first_rx: std::sync::Mutex::new(Some(release_rx)),
        },
        Duration::from_secs(1),
    ));

    let probe_first = Arc::clone(&probe);
    let first = std::thread::spawn(move || probe_first.probe(Duration::from_millis(500)));
    entered_rx
        .recv_timeout(Duration::from_secs(1))
        .expect("first probe should enter inner.probe");

    probe.invalidate();

    let (second_done_tx, second_done_rx) = mpsc::channel();
    let probe_second = Arc::clone(&probe);
    let second = std::thread::spawn(move || {
        let state = probe_second.probe(Duration::from_millis(500));
        let _ = second_done_tx.send(state);
        state
    });

    // 第二次探测发生在 invalidate 之后，不应被第一次探测持有的缓存锁阻塞。
    let second_state = second_done_rx
        .recv_timeout(Duration::from_millis(200))
        .expect("probe after invalidate must not block behind in-flight probe mutex");
    assert_eq!(second_state, NetworkState::Campus);

    let _ = release_tx.send(());
    assert_eq!(first.join().unwrap(), NetworkState::Unknown);
    assert_eq!(second.join().unwrap(), NetworkState::Campus);
    // 确认第一次慢探测结束后不会用过时结果覆盖新缓存。
    assert_eq!(
        probe.probe(Duration::from_millis(500)),
        NetworkState::Campus
    );
}

#[test]
fn probe_async_runs_off_tokio_worker_and_is_cancellation_safe() {
    use std::sync::{
        Arc, Mutex,
        atomic::{AtomicUsize, Ordering},
    };
    use tokio::sync::Notify;

    struct BlockingThreadProbe {
        calls: AtomicUsize,
        worker_threads: Mutex<Vec<std::thread::ThreadId>>,
        entered: Arc<Notify>,
        release: Arc<std::sync::Condvar>,
        released: Arc<Mutex<bool>>,
    }

    impl GatewayProbe for BlockingThreadProbe {
        fn probe(&self, _budget: Duration) -> NetworkState {
            self.calls.fetch_add(1, Ordering::SeqCst);
            self.worker_threads
                .lock()
                .unwrap()
                .push(std::thread::current().id());
            self.entered.notify_waiters();
            let mut flag = self.released.lock().unwrap();
            while !*flag {
                flag = self.release.wait(flag).unwrap();
            }
            NetworkState::Campus
        }
    }

    struct ArcProbe(Arc<BlockingThreadProbe>);
    impl GatewayProbe for ArcProbe {
        fn probe(&self, budget: Duration) -> NetworkState {
            self.0.probe(budget)
        }
    }

    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();

    rt.block_on(async move {
        let tokio_thread = std::thread::current().id();
        let entered = Arc::new(Notify::new());
        let release = Arc::new(std::sync::Condvar::new());
        let released = Arc::new(Mutex::new(false));

        let inner = Arc::new(BlockingThreadProbe {
            calls: AtomicUsize::new(0),
            worker_threads: Mutex::new(Vec::new()),
            entered: Arc::clone(&entered),
            release: Arc::clone(&release),
            released: Arc::clone(&released),
        });

        let probe = Arc::new(CachingGatewayProbe::new(
            ArcProbe(Arc::clone(&inner)),
            Duration::from_secs(5),
        ));

        let p1 = Arc::clone(&probe);
        let h1 = tokio::spawn(async move { p1.probe_async(Duration::from_millis(500)).await });
        entered.notified().await;

        let p2 = Arc::clone(&probe);
        let h2 = tokio::spawn(async move { p2.probe_async(Duration::from_millis(500)).await });
        tokio::task::yield_now().await;

        // 在单线程 Tokio 运行时上，其它异步任务不会被正在进行的网关探测卡死。
        let tick_completed = Arc::new(AtomicUsize::new(0));
        let tick_clone = Arc::clone(&tick_completed);
        let ticker = tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(10)).await;
            tick_clone.fetch_add(1, Ordering::SeqCst);
        });
        ticker.await.unwrap();
        assert_eq!(tick_completed.load(Ordering::SeqCst), 1);

        // 取消首个领导者任务，验证后续等待者不会挂死。
        h1.abort();
        let _ = h1.await;

        *released.lock().unwrap() = true;
        release.notify_all();

        assert_eq!(h2.await.unwrap(), NetworkState::Campus);
        assert_eq!(inner.calls.load(Ordering::SeqCst), 1);
        let threads = inner.worker_threads.lock().unwrap();
        assert_eq!(threads.len(), 1);
        assert_ne!(
            threads[0], tokio_thread,
            "gateway probe must execute on blocking pool, not Tokio worker thread"
        );
    });
}
