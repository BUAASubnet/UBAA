//! 阳光打卡分类、项目、统计、学期概览与记录查询。

use crate::domain::{YgdkOverview, YgdkRecordsPage};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::runtime::ClientRuntime;
use crate::session::business_cache::{BusinessMaterial, BusinessScope};

use super::YgdkCredential;
use super::auth::ensure_login;
use super::http::{ensure_active_credential, is_pre_send_credential_error, post, post_with_query};
use super::parser::{
    classifies_fallback, error, integer, list, parse_envelope, parse_overview, parse_records,
    string,
};

const EMPTY_SUCCESS_ENVELOPE: &str = r#"{"code":1,"result":{}}"#;

pub(crate) struct YgdkOverviewContext {
    pub(crate) overview: YgdkOverview,
    pub(crate) complete: bool,
    pub(crate) generation: u64,
    pub(crate) credential: super::YgdkCredential,
}

pub(crate) async fn get_overview_observed(
    runtime: &mut ClientRuntime,
) -> Result<(YgdkOverview, bool)> {
    get_overview_context(runtime)
        .await
        .map(|context| (context.overview, context.complete))
}

pub(crate) async fn get_overview_context(
    runtime: &mut ClientRuntime,
) -> Result<YgdkOverviewContext> {
    match get_overview_context_once(runtime).await {
        Err(error)
            if error.is_business_authentication()
                || (error.code == ErrorCode::AuthenticationRequired
                    && is_pre_send_credential_error(&error)) =>
        {
            get_overview_context_once(runtime).await
        }
        result => result,
    }
}

pub(crate) async fn get_overview_context_once(
    runtime: &mut ClientRuntime,
) -> Result<YgdkOverviewContext> {
    let credential = ensure_login(runtime).await?;
    let generation = runtime.feature_state().ygdk.generation();
    let stamp = runtime.business_rejection_stamp();
    let result = overview_with_credential(runtime, &credential, generation).await;
    if result
        .as_ref()
        .is_err_and(UbaaError::is_business_authentication)
    {
        reject_credential(runtime, stamp, &credential);
    }
    result
}

async fn overview_with_credential(
    runtime: &mut ClientRuntime,
    credential: &YgdkCredential,
    generation: u64,
) -> Result<YgdkOverviewContext> {
    ensure_active_credential(runtime, generation, credential)?;
    let mut lane = runtime.parallel_read();
    let (classify, term) = tokio::join!(biased;
        post(runtime, "/api/Front/Clockin/Classify/getList", credential, generation, &[]),
        post(&mut lane, "/api/Front/Clockin/Term/get", credential, generation, &[]),
    );
    runtime.merge_read_context(lane);
    let classify = classify?;
    ensure_active_credential(runtime, generation, credential)?;
    let classifies = parse_envelope(&classify)?;
    let selected = classifies
        .as_object()
        .and_then(|v| {
            list(v, "list").into_iter().find_map(|v| {
                let o = v.as_object()?.clone();
                (string(&o, "name").is_some_and(|n| n.contains("体育"))).then_some(o)
            })
        })
        .or_else(|| classifies_fallback(&classifies))
        .ok_or_else(|| error("未获取到阳光打卡分类"))?;
    let classify_id =
        integer(&selected, "classify_id").ok_or_else(|| error("阳光打卡分类缺少标识"))?;
    let query = [
        ("page", "1".to_owned()),
        ("limit", "1000".to_owned()),
        ("classify_id", classify_id.to_string()),
    ];
    let (term, term_complete) = optional_success_response(term)?;
    ensure_active_credential(runtime, generation, credential)?;
    let count_params = [
        ("classify_id", classify_id.to_string()),
        ("user_id", credential.uid.to_string()),
    ];
    let mut lane = runtime.parallel_read();
    let (items, count) = tokio::join!(biased;
        post_with_query(runtime, "/api/Front/Clockin/Item/getList", credential, generation, &query),
        post(&mut lane, "/api/Front/Clockin/Clockin/getCount", credential, generation, &count_params),
    );
    runtime.merge_read_context(lane);
    let items = items?;
    ensure_active_credential(runtime, generation, credential)?;
    parse_envelope(&items)?;
    let (count, count_complete) = optional_success_response(count)?;
    ensure_active_credential(runtime, generation, credential)?;
    let mut overview = parse_overview(&classify, &items, &count, &term)?;
    let complete = overview_complete(count_complete, term_complete, &overview.summary);
    overview.complete = complete;
    Ok(YgdkOverviewContext {
        overview,
        complete,
        generation,
        credential: credential.clone(),
    })
}

fn overview_complete(
    count_complete: bool,
    term_complete: bool,
    summary: &crate::domain::YgdkTermSummary,
) -> bool {
    count_complete && term_complete && (summary.term_id.is_none() || !summary.term_count_unobserved)
}

fn optional_success_response(response: Result<String>) -> Result<(String, bool)> {
    match response {
        Ok(body) => match parse_envelope(&body) {
            Ok(_) => Ok((body, true)),
            Err(error) if error.code == ErrorCode::AuthenticationRequired => Err(error),
            Err(_) => Ok((EMPTY_SUCCESS_ENVELOPE.to_owned(), false)),
        },
        Err(error)
            if matches!(
                error.code,
                ErrorCode::AuthenticationRequired | ErrorCode::UpdateRequired
            ) || error.is_campus_network_required()
                || is_pre_send_credential_error(&error) =>
        {
            Err(error)
        }
        Err(_) => Ok((EMPTY_SUCCESS_ENVELOPE.to_owned(), false)),
    }
}

/// 查询阳光打卡历史记录。
pub(crate) async fn get_records(
    runtime: &mut ClientRuntime,
    page: i32,
    size: i32,
    classify_id: Option<i32>,
) -> Result<YgdkRecordsPage> {
    if page <= 0 || size <= 0 {
        return Err(UbaaError::new(
            ErrorCode::InvalidInput,
            ErrorKind::Input,
            false,
            "分页参数无效",
        ));
    }
    let context = if let Some(classify_id) = classify_id {
        let credential = ensure_login(runtime).await?;
        YgdkOverviewContext {
            overview: YgdkOverview {
                classify_id,
                ..YgdkOverview::default()
            },
            complete: true,
            generation: runtime.feature_state().ygdk.generation(),
            credential,
        }
    } else {
        get_overview_context(runtime).await?
    };
    get_records_in_context(runtime, &context, page, size)
        .await
        .map(|(data, _)| data)
}

pub(crate) async fn get_records_in_context(
    runtime: &mut ClientRuntime,
    context: &YgdkOverviewContext,
    page: i32,
    size: i32,
) -> Result<(YgdkRecordsPage, bool)> {
    ensure_active_credential(runtime, context.generation, &context.credential)?;
    let params = [
        ("page", page.to_string()),
        ("limit", size.to_string()),
        ("classify_id", context.overview.classify_id.to_string()),
        ("user_id", context.credential.uid.to_string()),
    ];
    let stamp = runtime.business_rejection_stamp();
    let result = match post_with_query(
        runtime,
        "/api/Front/Clockin/Clockin/getList",
        &context.credential,
        context.generation,
        &params,
    )
    .await
    {
        Ok(body) => {
            ensure_active_credential(runtime, context.generation, &context.credential)?;
            parse_records(&body, &context.overview.items, page, size).map(|data| {
                let complete = super::parser::records_complete(&body, &data);
                (data, complete)
            })
        }
        Err(error) => Err(error),
    };
    if result
        .as_ref()
        .is_err_and(UbaaError::is_business_authentication)
    {
        reject_credential(runtime, stamp, &context.credential);
    }
    result
}

pub(super) fn reject_credential(
    runtime: &mut ClientRuntime,
    stamp: Option<crate::session::business_cache::BusinessCacheStamp>,
    credential: &YgdkCredential,
) {
    runtime.reject_business_material(
        stamp,
        BusinessScope::Ygdk,
        &BusinessMaterial::Ygdk(credential.clone()),
    );
    runtime
        .feature_state()
        .ygdk
        .clear_credential_if_matches(credential);
}

#[cfg(test)]
mod tests {
    use super::optional_success_response;
    use crate::error::{ErrorCode, ErrorKind, UbaaError};

    #[test]
    fn 假期无学期时_term_count_unobserved_仍判定为完整() {
        let overview = super::parse_overview(
            r#"{"code":1,"result":{"list":[{"classify_id":1,"name":"体育"}]}}"#,
            r#"{"code":1,"result":{"list":[{"item_id":2,"name":"跑步"}]}}"#,
            r#"{"code":1,"result":{}}"#,
            r#"{"code":1,"result":{}}"#,
        )
        .unwrap();
        assert!(overview.summary.term_id.is_none());
        assert!(overview.summary.term_count_unobserved);
        assert!(super::overview_complete(true, true, &overview.summary));

        let active_term_overview = super::parse_overview(
            r#"{"code":1,"result":{"list":[{"classify_id":1,"name":"体育"}]}}"#,
            r#"{"code":1,"result":{"list":[{"item_id":2,"name":"跑步"}]}}"#,
            r#"{"code":1,"result":{}}"#,
            r#"{"code":1,"result":{"term_id":7,"name":"春季学期"}}"#,
        )
        .unwrap();
        assert!(active_term_overview.summary.term_id.is_some());
        assert!(active_term_overview.summary.term_count_unobserved);
        assert!(!super::overview_complete(
            true,
            true,
            &active_term_overview.summary
        ));
    }

    #[test]
    fn 可选请求不得吞掉发送入口的代次或会话_guard_失败() {
        for (code, kind, retryable, message) in [
            (
                ErrorCode::AuthenticationRequired,
                ErrorKind::Authentication,
                false,
                "阳光打卡业务会话已变化，请重新读取并确认",
            ),
            (
                ErrorCode::InternalError,
                ErrorKind::Internal,
                true,
                "阳光打卡本地会话状态检查失败",
            ),
        ] {
            let original = UbaaError::new(code, kind, retryable, message);
            let error = optional_success_response(Err(original))
                .expect_err("guard 失败必须终止 overview 组合");
            assert_eq!(
                (
                    error.code,
                    error.kind,
                    error.retryable,
                    error.message.as_str()
                ),
                (code, kind, retryable, message)
            );
        }
    }
}
