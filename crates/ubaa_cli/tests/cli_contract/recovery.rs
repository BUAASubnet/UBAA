use super::common::{Cli, login::LoginTransport};
use std::sync::atomic::Ordering::SeqCst;
use ubaa_core::facade::{AccountFence, UbaaError};
#[tokio::test]
async fn 会话过期与共享冲突只允许一次命令级恢复() {
    let expired = || UbaaError::authentication_required("合成会话过期");
    let conflict = || {
        let fence = AccountFence::new(1);
        fence.revoke();
        fence.check().unwrap_err()
    };
    // 主会话内部可在验票后重发一次资料请求。共享冲突直接交给命令层处理。
    for (errors, exit, reads) in [
        (vec![expired(), expired()], 0, 3),
        (vec![conflict()], 0, 2),
        (vec![conflict(), conflict()], 7, 2),
        (vec![expired(); 4], 3, 4),
    ] {
        let t = LoginTransport::default();
        t.faults.lock().unwrap().extend(errors);
        let cli = Cli::new(t.clone()).await;
        let result = cli.run(&["user", "show"], exit).await;
        assert_eq!(t.reads.load(SeqCst), reads);
        if exit == 0 {
            assert_eq!(result["data"]["username"], "fixture-user");
            assert_eq!(result["meta"]["resolvedRoute"], "direct");
        } else {
            assert!(result.get("data").is_none());
        }
    }
}
#[tokio::test]
async fn 选课响应丢失禁止补发() {
    let t = LoginTransport::default();
    let cli = Cli::new(t.clone()).await;
    let result = cli.run(&["bykc", "select", "--course-id", "42"], 5).await;
    assert_eq!(t.writes.load(SeqCst), 1);
    assert_eq!(result["error"]["code"], "outcome_unknown");
    assert_eq!(result["error"]["outcomeUnknown"], true);
    assert_eq!(result["error"]["retryable"], false);
}

#[tokio::test]
async fn 固定网关路线保留实际路由信息() {
    use ubaa_core::facade::ConnectionMode;
    let cli = Cli::open(LoginTransport::default(), Some(ConnectionMode::WebVpn)).await;
    let result = cli.run(&["user", "show"], 0).await;
    assert_eq!(result["meta"]["initialRoute"], "webvpn");
    assert_eq!(result["meta"]["resolvedRoute"], "webvpn");
    assert_eq!(result["meta"]["usedFallback"], false);
}
