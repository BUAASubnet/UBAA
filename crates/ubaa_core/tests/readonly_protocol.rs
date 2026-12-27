macro_rules! readonly_fixture {
    ($name:literal) => {
        include_str!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../fixtures/readonly/",
            $name
        ))
    };
}
mod academic;
mod classroom;
mod common;
mod judge;
mod signin_qr;
mod spoc;
