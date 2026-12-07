use super::support::ACCOUNT;
use super::test_tmp;
use ubaa_core::facade::{LoginInput, SecretValue};

pub(super) fn test_root(name: &str) -> test_tmp::TestTempDir {
    test_tmp::test_temp_dir(&format!("ubaa_m1_probe_{name}")).unwrap()
}

pub(super) fn login_input() -> LoginInput {
    LoginInput {
        username: ACCOUNT.into(),
        password: SecretValue::new("secret-password"),
    }
}
