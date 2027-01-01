//! 研讨室预约业务边界。
#![allow(clippy::missing_errors_doc)]

mod auth;
mod captcha;
mod crypto;
mod hangzhou_write;
mod http;
pub(crate) mod lock_display;
mod parser;
mod read;
mod sign;
mod site;
mod write;

#[allow(unused_imports)]
pub use captcha::build_captcha_check_form;
#[allow(unused_imports)]
pub(crate) use captcha::{CgyyCaptchaChallenge, solve_captcha_offset};
pub use hangzhou_write::validate_hangzhou_cgyy_form;
pub(crate) use hangzhou_write::{
    hangzhou_cancel_order, hangzhou_captcha, hangzhou_preflight_cancel,
    hangzhou_submit_reservation, validate_hangzhou_cancel, validate_request,
};
pub(crate) use read::{
    all_hangzhou_orders, get_day_info, get_hangzhou_day_info, get_hangzhou_orders,
    get_hangzhou_sites, get_lock_code, get_order_detail, get_orders, get_orders_observed,
    get_purpose_types_with_source, get_sites_observed,
};
#[allow(unused_imports)]
pub use write::build_submit_form;
pub use write::normalize_submit_request as normalize_cgyy_submit_request;
pub(crate) use write::{
    cancel_order, preflight_cancel_order, preflight_reservation, submit_reservation,
    validate_submit_request,
};

#[cfg(test)]
mod tests;

#[cfg(test)]
mod lock_log_tests;
