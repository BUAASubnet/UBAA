//! 构建于 Core 认证会话之上的校园功能模块。

pub(crate) mod academic;
pub(crate) mod bhpan;
pub(crate) mod campus;
pub(crate) mod campus_scope;
pub(crate) mod cloud_print;
mod decimal;
pub(crate) mod finance;
pub(crate) mod http;
pub(crate) mod pdf_image;
pub(crate) mod repair;

pub mod bykc;
pub mod cgyy;
pub mod classroom;
pub mod evaluation;
pub mod grades;
pub(crate) mod health_cloud;
pub(crate) mod hzsso;
pub(crate) mod ihome;
pub mod judge;
pub mod libbook;
pub(crate) mod mail;
pub(crate) mod msa;
mod multipart;
pub mod schedule;
pub mod signin;
pub mod spoc;
pub(crate) use crate::internal::route_state as state;
pub(crate) mod user;
pub mod ygdk;

pub(crate) use http::{
    body, check_response, get_with_headers, get_with_redirects, post_form, post_json,
    require_session,
};

#[cfg(test)]
mod auth_boundary_tests;
#[cfg(test)]
mod cloud_print_contract_tests;
pub(crate) mod dormitory;
#[cfg(test)]
mod ihome_tests;
