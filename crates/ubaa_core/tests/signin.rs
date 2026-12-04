#[path = "../../ubaa_test_support/src/test_tmp.rs"]
mod test_tmp;

#[allow(
    dead_code,
    reason = "签到与认证测试共用传输夹具，各自使用不同的辅助方法"
)]
#[path = "ibuaa_auth/fixture.rs"]
mod ibuaa_fixture;

#[path = "signin/write_authority.rs"]
mod write_authority;

#[path = "signin/scan.rs"]
mod scan;

#[test]
fn 允许目标在最终写前复核并只提交一次() {
    write_authority::allowed_target_is_rechecked_and_submitted_once_with_separated_identifiers();
}
