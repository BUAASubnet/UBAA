//! 原子写入口统一委托给 `CommandExecutor`，不得重复解析或绕过统一失效收尾。
use super::{count_sequence, function_body, rust_tokens, source};

pub(super) fn assert_cgyy_cancel_atomic_route_boundary(facade_dir: &std::path::Path) -> usize {
    let tokens = rust_tokens(&source(&facade_dir.join("write/reservations.rs")));
    let body = function_body(&tokens, "cgyy_cancel_order").expect("定位场馆取消入口");
    assert_eq!(count_sequence(body, &["execute_command_write", "("]), 1);
    assert_eq!(count_sequence(body, &["resolve_operation", "("]), 0);

    let atomic =
        function_body(&tokens, "cgyy_cancel_order_if_route_matches").expect("定位场馆取消原子入口");
    assert_eq!(count_sequence(atomic, &["resolve_operation", "("]), 1);
    assert_eq!(
        count_sequence(
            atomic,
            &["resolution", ".", "mode", "!", "=", "expected_route"]
        ),
        1
    );
    assert_eq!(count_sequence(atomic, &["cgyy_cancel_order", "("]), 1);
    1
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
    assert_eq!(count_sequence(atomic, &["resolve_operation", "("]), 1);
    assert_eq!(
        count_sequence(
            atomic,
            &["resolution", ".", "mode", "!", "=", "expected_route"]
        ),
        1,
        "阳光打卡原子入口必须在执行器前比较唯一解析路线"
    );
    assert_eq!(count_sequence(atomic, &["ygdk_submit", "("]), 1);
    1
}

pub(super) fn assert_evaluation_submit_atomic_route_boundary(
    facade_dir: &std::path::Path,
) -> usize {
    let tokens = rust_tokens(&source(&facade_dir.join("write/evaluation.rs")));
    let body = function_body(&tokens, "evaluation_submit_courses").expect("定位评教提交入口");
    assert_eq!(count_sequence(body, &["validate_request", "("]), 1);
    assert_eq!(count_sequence(body, &["execute_command_write", "("]), 1);

    let atomic = function_body(&tokens, "evaluation_submit_courses_if_route_matches")
        .expect("定位评教 expected-route 原子入口");
    assert_eq!(count_sequence(atomic, &["validate_request", "("]), 1);
    assert_eq!(count_sequence(atomic, &["resolve_operation", "("]), 1);
    assert_eq!(
        count_sequence(
            atomic,
            &["resolution", ".", "mode", "!", "=", "expected_route"]
        ),
        1,
        "评教原子入口必须在 authority 前比较唯一解析路线"
    );
    assert_eq!(
        count_sequence(atomic, &["evaluation_submit_courses", "("]),
        1
    );
    1
}

pub(super) fn assert_shared_write_route_boundary(facade_dir: &std::path::Path) -> usize {
    let helpers = [
        ("write/campus.rs", "bykc_select_course"),
        ("write/campus.rs", "bykc_deselect_course"),
        ("write/campus.rs", "bykc_sign_course"),
        ("write/campus.rs", "signin_perform"),
        ("write/reservations.rs", "libbook_reserve"),
        ("write/reservations.rs", "libbook_cancel_booking"),
        ("write/reservations.rs", "cgyy_submit_reservation"),
        ("write/hangzhou_cgyy.rs", "hangzhou_cgyy_submit_reservation"),
        ("write/hangzhou_cgyy.rs", "hangzhou_cgyy_cancel_order"),
        ("write/library.rs", "library_loan_renew"),
    ];
    for (file, operation) in helpers {
        let tokens = rust_tokens(&source(&facade_dir.join(file)));
        let direct_body = function_body(&tokens, operation).expect("写入口存在");
        if operation == "signin_perform" {
            assert_eq!(
                count_sequence(direct_body, &["signin_perform_impl", "("]),
                1
            );
            let impl_body =
                function_body(&tokens, "signin_perform_impl").expect("signin_perform_impl 存在");
            assert_eq!(
                count_sequence(impl_body, &["execute_command_write", "("]),
                1
            );
        } else {
            assert_eq!(
                count_sequence(direct_body, &["execute_command_write", "("]),
                1,
                "{operation}"
            );
        }
        let atomic_name = format!("{operation}_if_route_matches");
        let atomic_body = function_body(&tokens, &atomic_name).expect("expected_route 入口存在");
        assert_eq!(
            count_sequence(atomic_body, &["resolve_write_route", "("]),
            1,
            "{atomic_name}"
        );
        assert_eq!(
            count_sequence(atomic_body, &["Some", "(", "expected_route", ")"]),
            1
        );
        let delegate = if operation == "signin_perform" {
            "signin_perform_impl"
        } else {
            operation
        };
        assert_eq!(
            count_sequence(atomic_body, &[delegate, "("]),
            1,
            "{atomic_name}"
        );
    }
    let executor_tokens = rust_tokens(&source(&facade_dir.join("command_executor.rs")));
    let exec_body = function_body(&executor_tokens, "execute_command_write_inner")
        .expect("定位 CommandExecutor 写执行中心");
    assert_eq!(count_sequence(exec_body, &["select_initial_route", "("]), 1);
    assert_eq!(count_sequence(exec_body, &["invalidate", "("]), 1);
    let routing_tokens = rust_tokens(&source(&facade_dir.join("routing.rs")));
    let resolver =
        function_body(&routing_tokens, "resolve_write_route").expect("共同写路线辅助存在");
    assert_eq!(count_sequence(resolver, &["resolve_operation", "("]), 1);
    assert_eq!(
        count_sequence(resolver, &["resolution", ".", "mode", "!", "=", "expected"]),
        1
    );
    helpers.len()
}
