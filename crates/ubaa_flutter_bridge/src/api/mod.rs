pub mod ai;
pub mod app_service;
#[path = "client/cache.rs"]
pub mod cache;
pub mod client;
#[path = "client/initialization.rs"]
pub mod initialization;
pub mod interactive_auth;
pub mod mail;
pub mod mirrors;
pub mod read;
pub mod simple;
pub mod write;

pub mod sensitive;

pub mod health_cloud;
pub mod ihome;

pub mod campus;
pub mod dormitory;
pub mod finance;

pub mod agenda;
pub mod bhpan;
pub mod cloud_print;
pub mod cloud_sync;
