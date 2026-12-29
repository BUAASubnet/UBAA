use super::{Context, OpSuccess, Output};
use crate::session::Binding;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use ubaa_core::facade::{
    CacheCompleteness, CacheInvalidation, CachePayload, CacheQuery, ConnectionMode,
};

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Read {
    /// 使用 Core 查询名或带参数的查询对象，例如 `ScheduleTerms` 或 `{"Grades":{"term":"学期"}}`。
    query: CacheQuery,
}
#[derive(Serialize, JsonSchema)]
pub(super) struct Record {
    #[schemars(with = "serde_json::Value")]
    payload: CachePayload,
    fetched_at: i64,
    source_route: ConnectionMode,
    complete: bool,
    last_attempt_at: i64,
    last_attempt_succeeded: bool,
    last_verified_at: i64,
}

pub(super) async fn read(ctx: Context, input: Read) -> Output<Option<Record>> {
    let bound = ctx.bind_online(Binding::Read).await?;
    let record = bound.client.read_cached_query(input.query)?;
    Ok(OpSuccess::new(record.map(|r| Record {
        payload: r.payload,
        fetched_at: r.fetched_at,
        source_route: r.scope.route,
        complete: r.completeness == CacheCompleteness::Complete,
        last_attempt_at: r.last_attempt_at,
        last_attempt_succeeded: r.last_attempt_succeeded,
        last_verified_at: r.last_verified_at,
    })))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Invalidate {
    /// 失效范围所属的缓存路线。
    route: ConnectionMode,
    /// 仅使指定业务范围的缓存失效。
    scope: Scope,
}
#[derive(Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
enum Scope {
    Signin { date: String },
    Bykc { course_id: i64 },
    Cgyy { order_id: Option<i32> },
    Ygdk { classify_id: i32 },
    Evaluation,
    Library,
    Mail { folder: Option<String> },
    Spoc { assignment_id: String },
}
#[derive(Serialize, JsonSchema)]
pub(super) struct Invalidated {
    removed_entries: u64,
}

pub(super) async fn invalidate(ctx: Context, input: Invalidate) -> Output<Invalidated> {
    let impact = match input.scope {
        Scope::Signin { date } => CacheInvalidation::Signin { date },
        Scope::Bykc { course_id } => CacheInvalidation::Bykc { course_id },
        Scope::Cgyy { order_id } => CacheInvalidation::Cgyy { order_id },
        Scope::Ygdk { classify_id } => CacheInvalidation::Ygdk { classify_id },
        Scope::Evaluation => CacheInvalidation::Evaluation,
        Scope::Library => CacheInvalidation::Library,
        Scope::Mail { folder } => CacheInvalidation::Mail { folder },
        Scope::Spoc { assignment_id } => CacheInvalidation::Spoc { assignment_id },
    };
    let report = ctx
        .open_school_cache()
        .await?
        .invalidate(input.route, &impact)?;
    Ok(OpSuccess::new(Invalidated {
        removed_entries: report.removed_entries,
    }))
}
