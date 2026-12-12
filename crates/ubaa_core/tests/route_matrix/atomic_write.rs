//! 原子写入口统一委托给 `CommandExecutor`，在唯一路线解析内原子核对 `expected_route`，
//! 不得前置重复解析或绕过统一失效收尾。
use super::{count_sequence, function_body, rust_tokens, source};

pub(super) fn assert_cgyy_cancel_atomic_route_boundary(facade_dir: &std::path::Path) -> usize {
    let tokens = rust_tokens(&source(&facade_dir.join("write/reservations.rs")));
    let body = function_body(&tokens, "cgyy_cancel_order").expect("定位场馆取消入口");
    assert_eq!(count_sequence(body, &["execute_command_write", "("]), 1);
    assert_eq!(count_sequence(body, &["resolve_operation", "("]), 0);

    let atomic =
        function_body(&tokens, "cgyy_cancel_order_if_route_matches").expect("定位场馆取消原子入口");
    assert_eq!(
        count_sequence(atomic, &["execute_command_write_if_route_matches", "("]),
        1
    );
    assert_eq!(count_sequence(atomic, &["resolve_operation", "("]), 0);
    0
}

pub(super) fn assert_ygdk_submit_atomic_route_boundary(facade_dir: &std::path::Path) -> usize {
    let tokens = rust_tokens(&source(&facade_dir.join("write/campus.rs")));
    let body = function_body(&tokens, "ygdk_submit").expect("定位阳光打卡提交入口");
    assert_eq!(
        count_sequence(body, &["validate_ygdk_submit_pre_route", "("]),
        1,
        "ygdk_submit 必须在路线解析前完整校验本地输入"
    );
    assert_eq!(count_sequence(body, &["execute_command_write", "("]), 1);

    let atomic = function_body(&tokens, "ygdk_submit_if_route_matches")
        .expect("定位阳光打卡 expected-route 原子入口");
    assert_eq!(
        count_sequence(atomic, &["validate_ygdk_submit_pre_route", "("]),
        1,
        "ygdk_submit_if_route_matches 必须在路线解析前完整校验本地输入"
    );
    assert_eq!(
        count_sequence(atomic, &["execute_command_write_if_route_matches", "("]),
        1,
        "阳光打卡原子入口必须直接通过 CommandExecutor 单次原子比对 expected_route"
    );
    assert_eq!(count_sequence(atomic, &["resolve_operation", "("]), 0);
    0
}

pub(super) fn assert_evaluation_submit_atomic_route_boundary(
    facade_dir: &std::path::Path,
) -> usize {
    let tokens = rust_tokens(&source(&facade_dir.join("write/evaluation.rs")));
    let body = function_body(&tokens, "evaluation_submit_courses").expect("定位评教提交入口");
    assert_eq!(
        count_sequence(body, &["evaluation_submit_courses_inner", "("]),
        1
    );

    let atomic = function_body(&tokens, "evaluation_submit_courses_if_route_matches")
        .expect("定位评教 expected-route 原子入口");
    assert_eq!(
        count_sequence(atomic, &["evaluation_submit_courses_inner", "("]),
        1
    );
    assert_eq!(
        count_sequence(atomic, &["Some", "(", "expected_route", ")"]),
        1
    );

    let inner =
        function_body(&tokens, "evaluation_submit_courses_inner").expect("定位评教共享写执行入口");
    assert_eq!(count_sequence(inner, &["validate_request", "("]), 1);
    assert_eq!(
        count_sequence(inner, &["execute_command_write_classified", "("]),
        1
    );
    assert_eq!(count_sequence(inner, &["resolve_operation", "("]), 0);
    1
}

pub(super) fn assert_shared_write_route_boundary(facade_dir: &std::path::Path) -> usize {
    let direct_helpers = [
        ("write/campus.rs", "bykc_select_course"),
        ("write/campus.rs", "bykc_deselect_course"),
        ("write/campus.rs", "bykc_sign_course"),
        ("write/reservations.rs", "libbook_reserve"),
        ("write/reservations.rs", "libbook_cancel_booking"),
        ("write/reservations.rs", "cgyy_submit_reservation"),
    ];
    for (file, operation) in direct_helpers {
        let tokens = rust_tokens(&source(&facade_dir.join(file)));
        let direct_body = function_body(&tokens, operation).expect("写入口存在");
        assert_eq!(
            count_sequence(direct_body, &["execute_command_write", "("]),
            1,
            "{operation}"
        );
        let atomic_name = format!("{operation}_if_route_matches");
        let atomic_body = function_body(&tokens, &atomic_name).expect("expected_route 入口存在");
        assert_eq!(
            count_sequence(
                atomic_body,
                &["execute_command_write_if_route_matches", "("]
            ),
            1,
            "{atomic_name}"
        );
        assert_eq!(
            count_sequence(atomic_body, &["resolve_write_route", "("]),
            0
        );
    }

    let opt_helpers = [
        ("write/campus.rs", "signin_perform", "signin_perform_impl"),
        (
            "write/hangzhou_cgyy.rs",
            "hangzhou_cgyy_submit_reservation",
            "hangzhou_cgyy_submit_reservation_inner",
        ),
        (
            "write/hangzhou_cgyy.rs",
            "hangzhou_cgyy_cancel_order",
            "hangzhou_cgyy_cancel_order_inner",
        ),
        (
            "write/library.rs",
            "library_loan_renew",
            "library_loan_renew_inner",
        ),
    ];
    for (file, operation, inner_name) in opt_helpers {
        let tokens = rust_tokens(&source(&facade_dir.join(file)));
        let direct_body = function_body(&tokens, operation).expect("写入口存在");
        assert_eq!(
            count_sequence(direct_body, &[inner_name, "("]),
            1,
            "{operation}"
        );
        let atomic_name = format!("{operation}_if_route_matches");
        let atomic_body = function_body(&tokens, &atomic_name).expect("expected_route 入口存在");
        assert_eq!(
            count_sequence(atomic_body, &[inner_name, "("]),
            1,
            "{atomic_name}"
        );
        assert_eq!(
            count_sequence(atomic_body, &["Some", "(", "expected_route", ")"]),
            1
        );
        let inner_body = function_body(&tokens, inner_name).expect("共享内部写入口存在");
        assert_eq!(
            count_sequence(inner_body, &["execute_command_write_opt_route", "("]),
            1,
            "{inner_name}"
        );
    }

    let executor_tokens = rust_tokens(&source(&facade_dir.join("command_executor.rs")));
    let exec_body = function_body(&executor_tokens, "execute_command_write_inner")
        .expect("定位 CommandExecutor 写执行中心");
    assert_eq!(count_sequence(exec_body, &["select_initial_route", "("]), 1);
    assert_eq!(count_sequence(exec_body, &["expected_route"]), 2);
    let spoc = rust_tokens(&source(&facade_dir.join("write/spoc.rs")));
    let confirm =
        function_body(&spoc, "confirm_spoc_submit_assignment").expect("定位预检后提交入口");
    for body in [exec_body, confirm] {
        assert_eq!(count_sequence(body, &["apply_write_cache_effect", "("]), 1);
        assert_eq!(count_sequence(body, &["invalidate_write_cache", "("]), 0);
    }
    let apply = function_body(&executor_tokens, "apply_write_cache_effect")
        .expect("定位共享写后缓存策略入口");
    assert_eq!(count_sequence(apply, &["invalidate_write_cache", "("]), 1);
    let invalidate =
        function_body(&executor_tokens, "invalidate_write_cache").expect("定位共享写后失效入口");
    assert_eq!(count_sequence(invalidate, &["invalidate", "("]), 1);
    opt_helpers.len()
}
