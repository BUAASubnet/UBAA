#[cfg(test)]
mod tests {
    use crate::common::{assert_cli_schema, 合成传输, 客户端};
    use std::sync::{Mutex, atomic::Ordering};
    use ubaa_cli::command::{
        CommandControl, parse, prepare_input, runtime::execute_school_command,
    };
    use ubaa_core::facade::{
        AccountFence, ConnectionMode, ErrorCode, ErrorKind, UbaaClient, UbaaError,
    };
    #[tokio::test]
    async fn 生产后端沿用执行路线账号和原客户端关闭状态() {
        use ubaa_core::facade::with_command_route_owner;
        let (_temp, client, _transport) = 客户端().await;
        let profile = with_command_route_owner("fixture-a".into(), client.get_user_info())
            .await
            .unwrap();
        assert_eq!(profile.resolution.mode, ConnectionMode::Direct);
        assert_eq!(profile.data.username.as_deref(), Some("fixture-a"));
        let mismatch = with_command_route_owner("fixture-b".into(), client.get_user_info())
            .await
            .unwrap_err();
        assert_eq!(mismatch.error.code, ErrorCode::AuthenticationRequired);
        assert!(mismatch.resolution.is_some());
        assert_eq!(
            ubaa_core::facade::ReadFailure::classify(&mismatch),
            None,
            "异身份不能触发主会话恢复"
        );
        client.close_control().close();
        let closed = client.get_user_info().await.unwrap_err();
        assert!(closed.error.is_client_closed());
    }

    fn 认证过期() -> UbaaError {
        UbaaError::new(
            ErrorCode::AuthenticationRequired,
            ErrorKind::Authentication,
            false,
            "合成会话已过期",
        )
    }

    fn 共享版本变化() -> UbaaError {
        let guard = AccountFence::new(1);
        guard.revoke();
        let error = guard.check().unwrap_err();
        assert!(error.is_shared_account_conflict());
        error
    }

    async fn 执行命令(
        client: &UbaaClient,
        control: &CommandControl,
        args: &[&str],
    ) -> (i32, serde_json::Value) {
        let plan = parse(
            ["ubaa-cli", "--json"]
                .into_iter()
                .chain(args.iter().copied()),
        )
        .unwrap();
        let input = prepare_input(plan, &mut std::io::empty(), control).unwrap();
        let result = execute_school_command(&input, client, control, &Mutex::new(None)).await;
        let mut out = Vec::new();
        let code = result.render(control, &mut out, &mut Vec::new());
        let value = serde_json::from_slice(&out).unwrap();
        assert_cli_schema(&value);
        (code, value)
    }

    const 资料查询: &[&str] = &["user", "show"];

    async fn 命令客户端(
        permit: bool,
    ) -> (ubaa_test_support::TestTempDir, UbaaClient, 合成传输) {
        let (root, client, transport) = 客户端().await;
        let guard = ubaa_core::facade::AccountFence::new(1).with_session_retention(permit);
        client
            .activate_account_fence(&guard, Some("fixture-a".into()))
            .unwrap();
        (root, client, transport)
    }

    #[tokio::test]
    async fn 共享运行时禁止无恢复许可的只读命令补跑() {
        let (_temp, client, transport) = 命令客户端(false).await;
        transport
            .faults
            .lock()
            .unwrap()
            .extend([认证过期(), 认证过期()]);
        let (code, _) = 执行命令(&client, &CommandControl::default(), 资料查询).await;
        assert_eq!(transport.calls.load(Ordering::SeqCst), 2);
        assert_eq!(*transport.checks.lock().unwrap(), [ConnectionMode::Direct]);
        assert_eq!(code, 3);
    }

    #[tokio::test]
    async fn 只读恢复后只交付补跑结果() {
        let (_temp, client, transport) = 命令客户端(true).await;
        transport
            .faults
            .lock()
            .unwrap()
            .extend([认证过期(), 认证过期()]);
        let (code, value) = 执行命令(&client, &CommandControl::default(), 资料查询).await;
        assert_eq!(transport.calls.load(Ordering::SeqCst), 3);
        assert_eq!(
            *transport.checks.lock().unwrap(),
            [ConnectionMode::Direct, ConnectionMode::Direct]
        );
        assert_eq!(code, 0);
        assert_eq!(value["ok"], true);
    }

    #[tokio::test]
    async fn 只读跨进程更新与认证过期共用一次补跑() {
        use ConnectionMode::{Direct, WebVpn};
        for (errors, checks) in [
            (
                vec![认证过期(), 认证过期(), 认证过期(), 认证过期()],
                vec![Direct, Direct, Direct],
            ),
            (
                vec![共享版本变化(), 认证过期(), 认证过期()],
                vec![Direct, WebVpn, Direct],
            ),
        ] {
            let (_temp, client, transport) = 命令客户端(true).await;
            transport.faults.lock().unwrap().extend(errors.clone());
            let (code, value) = 执行命令(&client, &CommandControl::default(), 资料查询).await;
            assert_eq!(transport.calls.load(Ordering::SeqCst), errors.len());
            assert_eq!(*transport.checks.lock().unwrap(), checks);
            assert_eq!(code, 3);
            assert_eq!(value["error"]["code"], "authentication_required");
        }
    }

    #[tokio::test]
    async fn 只读未确定路线的认证错误和网络错误不触发恢复() {
        let (_temp, client, transport) = 命令客户端(true).await;
        let unresolved = ubaa_core::facade::RoutedError {
            error: 认证过期(),
            resolution: None,
        };
        assert_eq!(ubaa_core::facade::ReadFailure::classify(&unresolved), None);
        transport.faults.lock().unwrap().push_back(UbaaError::new(
            ErrorCode::NetworkError,
            ErrorKind::Network,
            true,
            "合成网络错误",
        ));
        let (_, value) = 执行命令(&client, &CommandControl::default(), 资料查询).await;
        assert_eq!(transport.calls.load(Ordering::SeqCst), 1);
        assert!(transport.checks.lock().unwrap().is_empty());
        assert_eq!(value["ok"], false);
    }

    #[tokio::test]
    async fn 只读恢复失败保留首次错误和路线() {
        for (mode, expected_exit, expected_code, retained) in [
            // 验票明确失效（401）时保留首次业务认证错误且不二次恢复；
            // 验票遇到瞬时上游故障（503）时自 088c796f8 起原样透传 upstream_unavailable 并保留本地会话。
            (None, 3, "authentication_required", false),
            (Some("transient"), 5, "upstream_unavailable", true),
        ] {
            let (_temp, client, transport) = 命令客户端(true).await;
            *transport.mode.lock().unwrap() = mode;
            transport.faults.lock().unwrap().extend([认证过期()]);
            let (code, value) = 执行命令(&client, &CommandControl::default(), 资料查询).await;
            assert_eq!(transport.calls.load(Ordering::SeqCst), 1);
            assert_eq!(*transport.checks.lock().unwrap(), [ConnectionMode::Direct]);
            assert_eq!(code, expected_exit);
            assert_eq!(value["error"]["code"], expected_code);
            assert_eq!(value["meta"]["resolvedRoute"], "direct");
            assert_eq!(
                client.active_routes().contains(&ConnectionMode::Direct),
                retained
            );
        }
    }

    #[tokio::test]
    async fn 只读恢复中取消会丢弃等待且不补跑() {
        let (_temp, client, transport) = 命令客户端(true).await;
        let control = CommandControl::default();
        *transport.cancel.lock().unwrap() = Some(control.clone());
        transport.faults.lock().unwrap().extend([认证过期()]);
        let (code, value) = tokio::time::timeout(
            std::time::Duration::from_secs(5),
            执行命令(&client, &control, 资料查询),
        )
        .await
        .unwrap();
        assert_eq!(code, 7);
        assert_eq!(value["error"]["code"], "internal_error");
        assert_eq!(transport.calls.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn 学校写入在发送前认证失败或共享冲突后不补跑命令() {
        for (failures, checks) in [
            (vec![认证过期(), 认证过期()], vec![ConnectionMode::Direct]),
            (vec![共享版本变化()], vec![]),
        ] {
            let (_temp, client, transport) = 命令客户端(true).await;
            let attempts = failures.len();
            transport.faults.lock().unwrap().extend(failures);
            let (_, value) = 执行命令(
                &client,
                &CommandControl::default(),
                &[
                    "libbook",
                    "cancel",
                    "--booking-id",
                    "booking-safe",
                    "--confirm-write",
                ],
            )
            .await;
            assert_eq!(transport.calls.load(Ordering::SeqCst), attempts);
            assert_eq!(*transport.checks.lock().unwrap(), checks);
            assert_eq!(value["ok"], false);
        }
    }
}
