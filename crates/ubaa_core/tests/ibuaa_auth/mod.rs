//! 使用合成企业证书和 HTTP 响应核对 i 北航门面接线。

use crate::ibuaa_fixture as fixture;
mod lifecycle;

use fixture::{ACCOUNT, Fixture};
use ubaa_core::facade::ConnectionMode;

#[tokio::test]
async fn 原生密码拒绝由普通统一认证核实() {
    let fixture = Fixture::new();
    fixture.native.reject_password();
    let client = fixture.client();
    let result = client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();

    assert_eq!(result.data.school_id.as_deref(), Some(ACCOUNT));
    assert_eq!(fixture.native.commands(), [5006]);
    assert_eq!(fixture.sso.password_posts(), 1);
}

use ubaa_core::facade::testing::{FileSessionStore, from_webvpn_url, to_webvpn_url};
use ubaa_core::facade::{ErrorCode, InteractiveRouteState, LoginReadiness, RoutePolicy};

const NATIVE_LOGIN: &[u64] = &[5006, 3004, 10, 2251, 131];

#[tokio::test]
async fn 固定路线通过原生登录及验票() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let fixture = Fixture::new();
        if route == ConnectionMode::WebVpn {
            fixture.sso.use_html_callback();
        }
        let client = fixture.client();
        let result = client
            .login_required_route(route, Fixture::input())
            .await
            .unwrap();
        assert_eq!(result.data.school_id.as_deref(), Some(ACCOUNT));
        assert_eq!(fixture.native.commands(), NATIVE_LOGIN);
        assert_eq!(fixture.sso.password_posts(), 0);
        let sent = fixture.sso.requests();
        assert!(sent.iter().any(|r| r.url.contains("/serviceValidate?")));
        assert_eq!(
            sent.iter().any(|r| r.url.contains("cas_login%3Dtrue")),
            route == ConnectionMode::WebVpn
        );
        assert_eq!(
            sent.iter().any(|r| r.url.contains("/cas/redirect.html")),
            route == ConnectionMode::WebVpn
        );
        assert!(sent.iter().all(|r| {
            let direct = from_webvpn_url(&r.url).unwrap();
            let host = url::Url::parse(&direct).unwrap();
            !matches!(
                host.host_str(),
                Some("open.weixin.qq.com" | "uc.buaa.edu.cn")
            )
        }));
    }
}

#[tokio::test]
async fn 显式双路线登录共享原生票据() {
    let fixture = Fixture::new();
    let client = fixture.client();
    let result = client.login(Fixture::dual_input()).await.unwrap();
    assert_eq!(result.readiness, LoginReadiness::AllReady);
    assert_eq!(fixture.native.commands(), [5006, 3004, 10, 2251, 131, 131]);
    assert_eq!(fixture.sso.password_posts(), 0);
}

#[tokio::test]
async fn 静默登录两条路线各自授权且只交换一次原生会话() {
    for (policy, expected) in [
        (RoutePolicy::Direct, &[5006, 3004, 10, 2251, 131][..]),
        (RoutePolicy::Auto, &[5006, 3004, 10, 2251, 131, 131][..]),
    ] {
        let fixture = Fixture::new();
        let client = fixture.client_for(policy);
        let login = client
            .interactive_login_cancellation()
            .begin(ACCOUNT)
            .unwrap();
        client.prepare_quiet_login_for(&login).await.unwrap();
        assert_eq!(fixture.sso.requests(), []);
        let result = client
            .submit_quiet_login(&login, Fixture::dual_input())
            .await
            .unwrap();
        assert_eq!(result.routes[0].state, InteractiveRouteState::Ready);
        if policy == RoutePolicy::Auto {
            assert_eq!(result.routes[1].state, InteractiveRouteState::Ready);
        }
        assert_eq!(fixture.native.commands(), expected);
        assert_eq!(fixture.sso.password_posts(), 0);
    }
}

#[tokio::test]
async fn 绑定密钥会保存内存票据且新实例只做续期() {
    let fixture = Fixture::new();
    let mut first = fixture.client();
    first
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert!(!fixture.ticket().exists());
    Fixture::bind(&mut first);
    assert!(fixture.ticket().exists());
    assert!(
        !std::fs::read_to_string(fixture.root.join("session.json"))
            .unwrap()
            .contains("synthetic-tgt")
    );
    drop(first);

    let mut reopened = fixture.client();
    Fixture::bind(&mut reopened);
    reopened
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert_eq!(
        &fixture.native.commands()[NATIVE_LOGIN.len()..],
        [3004, 10, 2251, 131]
    );
}

#[tokio::test]
async fn 服务端拒绝旧票据时只重做一次密码认证并保存新票据() {
    let fixture = Fixture::new();
    seed_ticket(&fixture).await;
    fixture.native.reject_renewal(ErrorCode::BusinessRejected);
    let mut client = fixture.client();
    Fixture::bind(&mut client);
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert_eq!(
        &fixture.native.commands()[NATIVE_LOGIN.len()..],
        [3004, 5006, 3004, 10, 2251, 131]
    );
    drop(client);
    let mut reopened = fixture.client();
    Fixture::bind(&mut reopened);
    reopened
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert_eq!(
        fixture.native.seen_tickets().last().unwrap(),
        b"synthetic-tgt-2"
    );
}

#[tokio::test]
async fn 续期超时保留票据并回退普通登录() {
    let fixture = Fixture::new();
    seed_ticket(&fixture).await;
    let original = std::fs::read(fixture.ticket()).unwrap();
    fixture.native.reject_renewal(ErrorCode::Timeout);
    let mut client = fixture.client();
    Fixture::bind(&mut client);
    client
        .login_required_route(ConnectionMode::WebVpn, Fixture::input())
        .await
        .unwrap();
    assert_eq!(&fixture.native.commands()[NATIVE_LOGIN.len()..], [3004]);
    assert_eq!(fixture.sso.password_posts(), 1);
    assert_eq!(std::fs::read(fixture.ticket()).unwrap(), original);
}

#[tokio::test]
async fn 缓存原生会话过期时复用内存票据续期并重新授权() {
    let fixture = Fixture::new();
    let client = fixture.client();
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    fixture.native.reject_authorizations(1);

    for route in [ConnectionMode::WebVpn, ConnectionMode::Direct] {
        client
            .login_required_route(route, Fixture::input())
            .await
            .unwrap();
    }

    assert_eq!(
        &fixture.native.commands()[NATIVE_LOGIN.len()..],
        [131, 3004, 10, 2251, 131, 131]
    );
    assert_eq!(fixture.sso.password_posts(), 0);
}

#[tokio::test]
async fn 缓存原生会话和票据均被拒后只作一次原生密码认证() {
    for rejects in [1, 2] {
        let fixture = Fixture::new();
        let client = fixture.client();
        client
            .login_required_route(ConnectionMode::Direct, Fixture::input())
            .await
            .unwrap();
        fixture.native.reject_authorizations(rejects);
        fixture.native.reject_renewal(ErrorCode::BusinessRejected);

        client
            .login_required_route(ConnectionMode::WebVpn, Fixture::input())
            .await
            .unwrap();

        assert_eq!(
            &fixture.native.commands()[NATIVE_LOGIN.len()..],
            [131, 3004, 5006, 3004, 10, 2251, 131]
        );
        assert_eq!(fixture.sso.password_posts(), rejects - 1);
    }
}

#[tokio::test]
async fn 缓存原生会话过期且续期超时后仍可使用原票据() {
    for bind in [false, true] {
        let fixture = Fixture::new();
        let mut client = fixture.client();
        if bind {
            Fixture::bind(&mut client);
        }
        client
            .login_required_route(ConnectionMode::Direct, Fixture::input())
            .await
            .unwrap();
        let original = std::fs::read(fixture.ticket()).ok();
        fixture.native.reject_authorizations(1);
        fixture.native.reject_renewal(ErrorCode::Timeout);

        client
            .login_required_route(ConnectionMode::WebVpn, Fixture::input())
            .await
            .unwrap();
        assert_eq!(
            &fixture.native.commands()[NATIVE_LOGIN.len()..],
            [131, 3004]
        );
        assert_eq!(fixture.sso.password_posts(), 1);
        assert_eq!(std::fs::read(fixture.ticket()).ok(), original);

        client
            .login_required_route(ConnectionMode::Direct, Fixture::input())
            .await
            .unwrap();
        assert_eq!(
            &fixture.native.commands()[NATIVE_LOGIN.len() + 2..],
            [3004, 10, 2251, 131]
        );
        assert_eq!(
            fixture.native.seen_tickets().last().unwrap(),
            b"synthetic-tgt-1"
        );
    }
}

#[tokio::test]
async fn 缓存原生会话授权期间取消或会话冲突均不会续期或提交密码() {
    for canceled in [false, true] {
        let fixture = Fixture::new();
        let client = fixture.client();
        client
            .login_required_route(ConnectionMode::Direct, Fixture::input())
            .await
            .unwrap();
        fixture.native.reject_authorizations(1);
        let control = client.interactive_login_cancellation();
        let login = control.begin(ACCOUNT).unwrap();
        let other = FileSessionStore::new(&fixture.root).unwrap();
        fixture.native.hook(move |command| {
            if command == 131 {
                if canceled {
                    control.cancel();
                } else {
                    let revision = other.load_dual_versioned().unwrap().revision;
                    other.compare_exchange_dual(revision, None).unwrap();
                }
            }
        });

        let error = client
            .login_required_route_for(&login, ConnectionMode::Direct, Fixture::input())
            .await
            .unwrap_err();

        assert_eq!(error.is_session_conflict(), !canceled);
        assert_eq!(&fixture.native.commands()[NATIVE_LOGIN.len()..], [131]);
        assert_eq!(fixture.sso.password_posts(), 0);
    }
}

#[tokio::test]
async fn 并行静默登录共享缓存原生会话过期后的续期() {
    let fixture = Fixture::new();
    let client = fixture.client_for(RoutePolicy::Auto);
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    fixture.native.reject_authorizations(2);
    let scope = client
        .interactive_login_cancellation()
        .begin(ACCOUNT)
        .unwrap();
    client.prepare_quiet_login_for(&scope).await.unwrap();

    client
        .submit_quiet_login(&scope, Fixture::dual_input())
        .await
        .unwrap();

    assert_eq!(
        &fixture.native.commands()[NATIVE_LOGIN.len()..],
        [131, 131, 3004, 10, 2251, 131, 131]
    );
    assert_eq!(fixture.sso.password_posts(), 0);
}

#[tokio::test]
async fn 只有普通登录确认拒绝时清除票据并报告密码错误() {
    let fixture = Fixture::new();
    let mut first = fixture.client();
    Fixture::bind(&mut first);
    first
        .login_required_route(ConnectionMode::WebVpn, Fixture::input())
        .await
        .unwrap();
    drop(first);
    fixture.native.reject_renewal(ErrorCode::BusinessRejected);
    fixture.native.reject_password();
    fixture.sso.reject_password();
    let mut client = fixture.client();
    Fixture::bind(&mut client);
    let result = client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await;
    assert_eq!(result.unwrap_err().code, ErrorCode::InvalidCredentials);
    assert_eq!(
        &fixture.native.commands()[NATIVE_LOGIN.len()..],
        [3004, 5006]
    );
    assert!(!fixture.ticket().exists());
}

#[tokio::test]
async fn 未支持的完整性密钥和错误随机数均触发普通登录() {
    for (integrity, expected) in [(true, &[5006, 3004][..]), (false, &[5006, 3004, 10][..])] {
        let fixture = Fixture::new();
        if integrity {
            fixture.native.reject_integrity();
        } else {
            fixture.native.wrong_challenge();
        }
        fixture
            .client()
            .login_required_route(ConnectionMode::Direct, Fixture::input())
            .await
            .unwrap();
        assert_eq!(fixture.native.commands(), expected);
        assert_eq!(fixture.sso.password_posts(), 1);
    }
}

#[tokio::test]
async fn 错误回调和身份核验失败恢复普通登录所需的原始状态() {
    for target in [
        Some("https://user@app.buaa.edu.cn/uc/wap/qy-login/oauth-local?code=synthetic"),
        Some("https://app.buaa.edu.cn:444/uc/wap/qy-login/oauth-local?code=synthetic"),
        Some("https://app.buaa.edu.cn/uc/wap/qy-login/oauth-local?code="),
        None,
    ] {
        let fixture = Fixture::new();
        if let Some(target) = target {
            fixture.native.replace_callback(target);
        } else {
            fixture.sso.reject_bridge_identity();
        }
        let result = fixture
            .client()
            .login_required_route(ConnectionMode::Direct, Fixture::input())
            .await
            .unwrap();
        assert_eq!(result.data.school_id.as_deref(), Some(ACCOUNT));
        assert_eq!(fixture.native.commands(), NATIVE_LOGIN);
        assert_eq!(fixture.sso.password_posts(), 1);
    }
}

#[tokio::test]
async fn direct_拒绝网关包装的桥接地址() {
    let fixture = Fixture::new();
    fixture.sso.replace_start_redirect(
        &to_webvpn_url("https://app.buaa.edu.cn/uc/api/oauth/index").unwrap(),
    );
    fixture
        .client()
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert_eq!(fixture.native.commands(), [5006, 3004, 10, 2251]);
    assert_eq!(fixture.sso.password_posts(), 1);
}

#[tokio::test]
async fn 原生请求期间取消或会话冲突均终止认证() {
    let fixture = Fixture::new();
    let client = fixture.client();
    let cancel = client.interactive_login_cancellation();
    let login = cancel.begin(ACCOUNT).unwrap();
    fixture.native.hook(move |command| {
        if command == 5006 {
            cancel.cancel();
        }
    });
    let result = client
        .login_required_route_for(&login, ConnectionMode::Direct, Fixture::input())
        .await;
    assert!(result.is_err());
    assert_eq!(fixture.native.commands(), [5006]);
    assert_eq!(fixture.sso.requests(), []);

    let fixture = Fixture::new();
    let client = fixture.client();
    let other = FileSessionStore::new(&fixture.root).unwrap();
    fixture.native.hook(move |command| {
        if command == 5006 {
            other
                .compare_exchange_dual(other.load_dual_versioned().unwrap().revision, None)
                .unwrap();
        }
    });
    let result = client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await;
    assert!(result.unwrap_err().is_session_conflict());
    assert_eq!(fixture.native.commands(), [5006]);
    assert_eq!(fixture.sso.requests(), []);
}

#[tokio::test]
async fn 注销删除加密票据和内存会话() {
    let fixture = Fixture::new();
    let mut client = fixture.client();
    Fixture::bind(&mut client);
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert!(fixture.ticket().exists());
    client.logout().await.unwrap();
    assert!(!fixture.ticket().exists());
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert!(!fixture.ticket().exists());
    assert_eq!(
        &fixture.native.commands()[NATIVE_LOGIN.len()..],
        NATIVE_LOGIN
    );
}

async fn seed_ticket(fixture: &Fixture) {
    let mut first = fixture.client();
    Fixture::bind(&mut first);
    first
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert!(fixture.ticket().exists());
}

#[tokio::test]
async fn 多次密码登录和重认证稳定复用同一持久化设备标识() {
    let fixture = Fixture::new();
    let device_id_file = fixture.root.join("ibuaa_device_id");
    assert!(!device_id_file.exists());

    // 首次登录创建并落盘 device_id
    let mut first = fixture.client();
    Fixture::bind(&mut first);
    first
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert!(device_id_file.exists());
    let persisted = std::fs::read_to_string(&device_id_file).unwrap();
    assert_eq!(fixture.native.seen_device_ids(), [persisted.as_str()]);

    // 退出登录删除票据但保留 device_id，再次密码登录复用同一 device_id
    first.logout().await.unwrap();
    assert!(!fixture.ticket().exists());
    assert!(device_id_file.exists());
    first
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    Fixture::bind(&mut first);
    drop(first);

    // 新实例遇到旧票据被服务端拒绝（3004 拒 → 5006 重登）仍复用同一 device_id
    fixture.native.reject_renewal(ErrorCode::BusinessRejected);
    let mut reopened = fixture.client();
    reopened.bind_account_fence_with_diagnostics(
        Some(ubaa_core::facade::AccountFence::new(1)),
        Some(ACCOUNT.into()),
    );
    Fixture::bind(&mut reopened);
    reopened
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();

    // 扫码前的原地原生重认证也复用同一 device_id
    reopened
        .reauthenticate_ibuaa(Fixture::input())
        .await
        .unwrap();

    let seen = fixture.native.seen_device_ids();
    assert_eq!(seen.len(), 4);
    assert!(seen.iter().all(|id| id == &persisted));
}

#[tokio::test]
async fn 存量票据在缺少设备标识文件时自动继承并落盘() {
    let fixture = Fixture::new();
    seed_ticket(&fixture).await;
    let original = fixture.native.seen_device_ids()[0].clone();
    let device_id_file = fixture.root.join("ibuaa_device_id");

    // 模拟升级前只有 ibuaa_ticket.enc、没有 ibuaa_device_id 的存量目录
    std::fs::remove_file(&device_id_file).unwrap();
    assert!(!device_id_file.exists());

    // 新实例通过 TGT 续期后自动将存量 ticket.device.id 持久化到 ibuaa_device_id
    let mut reopened = fixture.client();
    Fixture::bind(&mut reopened);
    reopened
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert_eq!(std::fs::read_to_string(&device_id_file).unwrap(), original);

    // 即使之后 TGT 被踢失效重走 5006，依然沿用原来的存量设备标识
    drop(reopened);
    fixture.native.reject_renewal(ErrorCode::BusinessRejected);
    let mut third = fixture.client();
    Fixture::bind(&mut third);
    third
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert_eq!(
        fixture.native.seen_device_ids(),
        [original.clone(), original]
    );
}

#[tokio::test]
async fn 候选登录未提交前不落盘设备标识且提交后持久化() {
    let fixture = Fixture::new();
    let device_id_file = fixture.root.join("ibuaa_device_id");

    // 放弃的候选登录不写盘
    let abandoned = fixture.client();
    abandoned.begin_login_candidate().unwrap();
    abandoned.login(Fixture::dual_input()).await.unwrap();
    assert!(!device_id_file.exists());
    drop(abandoned);

    // 提交的候选登录在激活账号代次后持久化当次使用的 device_id
    let committed = fixture.client();
    committed.begin_login_candidate().unwrap();
    committed.login(Fixture::dual_input()).await.unwrap();
    assert!(!device_id_file.exists());
    let expected = fixture.native.seen_device_ids().last().unwrap().clone();
    let guard = ubaa_core::facade::AccountFence::new(1);
    committed
        .activate_account_fence(&guard, Some(ACCOUNT.into()))
        .unwrap();
    assert_eq!(std::fs::read_to_string(&device_id_file).unwrap(), expected);
}

#[tokio::test]
async fn 命令行入口区分设备名称() {
    let fixture = Fixture::new();
    let expected = if cfg!(target_os = "macos") {
        "UBAA-CLI-macOS"
    } else if cfg!(target_os = "windows") {
        "UBAA-CLI-Windows"
    } else if cfg!(target_os = "linux") {
        "UBAA-CLI-Linux"
    } else {
        "UBAA-CLI"
    };
    fixture.native.expect_device_name(expected);
    let client = fixture.client();
    client.set_ibuaa_surface(ubaa_core::facade::app_service::Surface::Command);
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    let names = fixture.native.seen_device_names();
    assert_eq!(names, [expected, expected, expected]);
}
