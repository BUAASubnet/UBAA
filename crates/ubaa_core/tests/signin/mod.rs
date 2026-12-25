use crate::ibuaa_fixture;
mod write_authority;

mod scan;

#[test]
fn 允许目标在最终写前复核并只提交一次() {
    write_authority::allowed_target_is_rechecked_and_submitted_once_with_separated_identifiers();
}
