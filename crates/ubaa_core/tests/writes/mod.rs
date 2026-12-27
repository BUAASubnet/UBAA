mod preflight;
mod routing_writes;
use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::Duration;

use crate::network_fixture as support;
use support::{
    ACCOUNT, CACHE_ACCOUNT, V2MockState, login_input, make_client, open_bound_cache, test_root,
};
use tokio::sync::Notify;
use ubaa_core::facade::{
    CacheKey, CacheLimits, CacheObservation, CachePayload, CacheQuery, CacheScope,
    CgyyCancelOrderRequest, ConnectionMode, CoreEvent, ErrorCode, NetworkState, OfflineRepository,
};
use zeroize::Zeroizing;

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
