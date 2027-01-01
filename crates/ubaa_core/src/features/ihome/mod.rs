//! iHome 读取与单次提交。
mod auth;
pub(crate) mod parser;
#[cfg(test)]
mod tests;
use crate::domain::{
    IhomeAppeal, IhomeConfig, IhomeCreateAppealRequest, IhomeFilter, IhomeNotice, IhomePage,
    IhomePendingEvaluationDepartment, IhomeQuery, IhomeReaction, IhomeScope,
    IhomeSubmitEvaluationRequest,
};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;
use parser::invalid;
use serde_json::{Value, json};
const BASE: &str = "https://i.buaa.edu.cn/api";
#[track_caller]
fn input_error() -> UbaaError {
    UbaaError::new(
        ErrorCode::InvalidInput,
        ErrorKind::Input,
        false,
        "iHome 查询参数无效",
    )
}
fn valid_id(id: i64) -> Result<()> {
    if id <= 0 { Err(input_error()) } else { Ok(()) }
}
pub(super) fn page_url(query: &IhomeQuery) -> Result<String> {
    if query.page < 1
        || !(1..=100).contains(&query.limit)
        || query.keyword.chars().count() > 200
        || query.category_id.is_some_and(|id| id <= 0)
    {
        return Err(input_error());
    }
    let path = match query.scope {
        IhomeScope::Public => "/appeal",
        IhomeScope::Mine => "/appeal/my_appreal",
        IhomeScope::Followed => "/appeal/my_follow",
        IhomeScope::Appraised => "/appraise/my_appraise",
    };
    let mut url = url::Url::parse(&format!("{BASE}{path}")).map_err(|_| invalid())?;
    {
        let mut p = url.query_pairs_mut();
        p.append_pair("limit", &query.limit.to_string())
            .append_pair("page", &query.page.to_string());
        if query.scope == IhomeScope::Public {
            if !query.keyword.trim().is_empty() {
                p.append_pair("keyword", query.keyword.trim());
            }
            if let Some(id) = query.category_id {
                p.append_pair("sqlb_id", &id.to_string());
            }
        }
        if matches!(query.scope, IhomeScope::Public | IhomeScope::Mine) {
            match query.filter {
                IhomeFilter::All => {}
                IhomeFilter::Newest => {
                    p.append_pair("publish_time", "1");
                }
                IhomeFilter::Oldest if query.scope == IhomeScope::Public => {
                    p.append_pair("publish_time", "0");
                }
                IhomeFilter::ReplyTime if query.scope == IhomeScope::Mine => {
                    p.append_pair("reply_time", "0");
                }
                IhomeFilter::Replied | IhomeFilter::Unreplied => {
                    p.append_pair(
                        if query.scope == IhomeScope::Mine {
                            "is_reply"
                        } else {
                            "reply"
                        },
                        if query.filter == IhomeFilter::Replied {
                            "1"
                        } else {
                            "0"
                        },
                    );
                }
                _ => return Err(input_error()),
            }
        }
    }
    Ok(url.to_string())
}
async fn read(runtime: &mut ClientRuntime, url: &str) -> Result<Value> {
    read_with(runtime, url, parser::envelope).await
}

async fn read_with<T>(
    runtime: &mut ClientRuntime,
    url: &str,
    parse: fn(&str) -> Result<T>,
) -> Result<T> {
    for attempt in 0..2 {
        let token = auth::ensure_token(runtime).await?;
        let generation = runtime.feature_state().ihome.snapshot().0;
        let result = read_once(runtime, url, &token, generation, parse).await;
        if result
            .as_ref()
            .is_err_and(UbaaError::is_business_authentication)
        {
            runtime.feature_state().ihome.clear();
            if attempt == 0 {
                continue;
            }
        }
        return result;
    }
    Err(invalid())
}

async fn read_once<T>(
    runtime: &mut ClientRuntime,
    url: &str,
    token: &str,
    generation: u64,
    parse: fn(&str) -> Result<T>,
) -> Result<T> {
    let expected = runtime.url(url)?;
    let request =
        HttpRequest::get(&expected).with_header("Authorization", format!("Bearer {token}"));
    let response = runtime
        .request_with_pre_send_check(request, |r| auth::check_generation(r, generation))
        .await?;
    auth::check_generation(runtime, generation)?;
    parse_response(runtime, &expected, &response, parse)
}

fn parse_response<T>(
    runtime: &ClientRuntime,
    expected: &str,
    response: &HttpResponse,
    parse: fn(&str) -> Result<T>,
) -> Result<T> {
    if response.final_url != expected {
        return Err(invalid());
    }
    super::http::check_primary_auth(runtime, response, expected)?;
    if response.status == 401 {
        return Err(
            super::http::http_status_error(response, "iHome").with_business_authentication()
        );
    }
    if response.status == 414 {
        return Err(UbaaError::new(
            ErrorCode::BusinessRejected,
            ErrorKind::Upstream,
            false,
            "请先阅读并同意 iHome 用户须知",
        )
        .with_diagnostic("response", "ihome_not_activated")
        .with_response(&response.body, Some(response.status)));
    }
    if !(200..300).contains(&response.status) {
        return Err(super::http::http_status_error(response, "iHome"));
    }
    parse(&crate::features::body(response)).map_err(|error| error.with_http_status(response.status))
}
pub(crate) async fn get_page(runtime: &mut ClientRuntime, query: &IhomeQuery) -> Result<IhomePage> {
    parser::page(&read(runtime, &page_url(query)?).await?, query.scope)
}
pub(crate) async fn get_detail(
    runtime: &mut ClientRuntime,
    id: i64,
    mine: bool,
) -> Result<IhomeAppeal> {
    valid_id(id)?;
    parser::appeal(
        &read(
            runtime,
            &format!(
                "{BASE}/appeal/{}{id}",
                if mine { "my_appreal/" } else { "" }
            ),
        )
        .await?,
    )
}
pub(crate) async fn get_config(runtime: &mut ClientRuntime) -> Result<IhomeConfig> {
    let settings_url = format!(
        "{BASE}/general_set_more?key%5B%5D=fabulous&key%5B%5D=fabulous_show\
            &key%5B%5D=open_to_users&key%5B%5D=distribution&key%5B%5D=appeal_title\
            &key%5B%5D=prompt_content&key%5B%5D=anonymous"
    );
    let types_url = format!("{BASE}/mobile/types?type_mark=SQLB");
    for attempt in 0..2 {
        let token = auth::ensure_token(runtime).await?;
        let generation = runtime.feature_state().ihome.snapshot().0;
        let mut lane = runtime.parallel_read();
        let (settings, types) = tokio::join!(biased;
            read_once(runtime, &settings_url, &token, generation, parser::envelope),
            read_once(&mut lane, &types_url, &token, generation, parser::envelope),
        );
        runtime.merge_read_context(lane);
        // 两项配置共用一次登录恢复，避免两个 401 互相清除新凭据。
        let result = settings.and_then(|settings| parser::config(&settings, &types?));
        if result
            .as_ref()
            .is_err_and(UbaaError::is_business_authentication)
        {
            runtime.feature_state().ihome.clear();
            if attempt == 0 {
                continue;
            }
        }
        return result;
    }
    Err(invalid())
}
pub(crate) async fn get_notices(runtime: &mut ClientRuntime) -> Result<Vec<IhomeNotice>> {
    parser::notices(&read(runtime, &format!("{BASE}/notice")).await?)
}
pub(crate) async fn get_notice(runtime: &mut ClientRuntime, id: i64) -> Result<IhomeNotice> {
    valid_id(id)?;
    parser::notice(&read(runtime, &format!("{BASE}/notice?id={id}")).await?)
}
pub(crate) async fn accept_agreement(runtime: &mut ClientRuntime) -> Result<()> {
    let state = runtime.feature_state();
    let _guard = state.ihome.mutation.lock().await;
    post_once(runtime, "user_agree", None, false).await
}

async fn post_once(
    runtime: &mut ClientRuntime,
    path: &str,
    body: Option<Value>,
    ambiguous_as_unknown: bool,
) -> Result<()> {
    let token = auth::ensure_token(runtime).await?;
    let state = runtime.feature_state();
    let generation = state.ihome.snapshot().0;
    let expected = runtime.url(&format!("{BASE}/{path}"))?;
    let request = match body {
        Some(json) => HttpRequest::post(&expected, json.to_string().into_bytes())
            .with_header("Content-Type", "application/json"),
        None => HttpRequest::post(&expected, vec![]),
    }
    .with_header("Authorization", format!("Bearer {token}"));
    let response = runtime
        .request_non_idempotent_with_pre_send_check(request, |r| {
            auth::check_generation(r, generation)
        })
        .await?;
    auth::check_generation(runtime, generation)?;
    let result = parse_response(runtime, &expected, &response, parser::expect_success);
    if result
        .as_ref()
        .is_err_and(UbaaError::is_business_authentication)
    {
        state.ihome.clear();
    }
    if ambiguous_as_unknown
        && let Err(error) = &result
        && matches!(
            error.code,
            ErrorCode::UpstreamUnavailable | ErrorCode::ParseError | ErrorCode::UpstreamChanged
        )
    {
        return Err(
            UbaaError::outcome_unknown("提交结果未确认，请刷新列表后核对")
                .with_response(&response.body, Some(response.status)),
        );
    }
    result
}

pub(crate) async fn create_appeal(
    runtime: &mut ClientRuntime,
    request: &IhomeCreateAppealRequest,
) -> Result<()> {
    if request.category_id <= 0 {
        return Err(UbaaError::invalid_input("所选诉求分类无效"));
    }
    let content = request.content.trim();
    if content.is_empty() || content.chars().count() > 300 {
        return Err(UbaaError::invalid_input("诉求内容须为 1 至 300 字"));
    }
    let state = runtime.feature_state();
    let _guard = state.ihome.mutation.lock().await;
    let config = get_config(runtime).await?;
    let department = config.distribution_department.ok_or_else(|| {
        UbaaError::invalid_input("当前平台未配置默认受理部门，暂不支持在应用内提交")
    })?;
    if !config
        .categories
        .iter()
        .any(|c| c.id == request.category_id)
    {
        return Err(UbaaError::invalid_input("所选诉求分类无效"));
    }
    if !request.public_visible && !config.open_to_users_enabled {
        return Err(UbaaError::invalid_input("平台当前未开放仅自己可见设置"));
    }
    if request.anonymous && !config.anonymous_enabled {
        return Err(UbaaError::invalid_input("平台当前未开放匿名诉求"));
    }
    let body = json!({
        "department": [department],
        "sqlb_id": request.category_id,
        "content_text": content,
        "user_is_show": i32::from(request.public_visible),
        "anonymous": i32::from(request.anonymous),
        "annex": []
    });
    post_once(runtime, "appeal", Some(body), true).await
}

pub(crate) async fn get_wait_evaluation_department(
    runtime: &mut ClientRuntime,
    appeal_id: i64,
) -> Result<Option<IhomePendingEvaluationDepartment>> {
    valid_id(appeal_id)?;
    read_with(
        runtime,
        &format!("{BASE}/appraise/wait_department/{appeal_id}"),
        parser::wait_evaluation_department,
    )
    .await
}

pub(crate) async fn submit_evaluation(
    runtime: &mut ClientRuntime,
    request: &IhomeSubmitEvaluationRequest,
) -> Result<Option<IhomePendingEvaluationDepartment>> {
    valid_id(request.appeal_id)?;
    let department = request.department_code.trim();
    if department.is_empty() || department.chars().count() > 64 {
        return Err(UbaaError::invalid_input("评价部门编码须为 1 至 64 个字符"));
    }
    if ![request.speed, request.satisfaction, request.degree]
        .into_iter()
        .all(|score| (1..=5).contains(&score))
    {
        return Err(UbaaError::invalid_input("各项评分须为 1 至 5 分"));
    }
    let content = request.content.trim();
    if content.chars().count() > 500 {
        return Err(UbaaError::invalid_input("评价内容不能超过 500 字"));
    }
    let state = runtime.feature_state();
    let _guard = state.ihome.mutation.lock().await;
    let body = json!({
        "department": department,
        "speed": request.speed,
        "satisfaction": request.satisfaction,
        "degree": request.degree,
        "content_text": content
    });
    post_once(
        runtime,
        &format!("appeal/{}/appraise", request.appeal_id),
        Some(body),
        true,
    )
    .await?;
    // 评价已经成功，后续查询失败时可单独刷新待评价部门。
    Ok(get_wait_evaluation_department(runtime, request.appeal_id)
        .await
        .unwrap_or(None))
}

pub(crate) async fn set_reaction(
    runtime: &mut ClientRuntime,
    id: i64,
    reaction: IhomeReaction,
    enabled: bool,
) -> Result<IhomeAppeal> {
    let state = runtime.feature_state();
    let _guard = state.ihome.mutation.lock().await;
    let before = get_detail(runtime, id, false).await?;
    let current = |v: &IhomeAppeal| {
        if reaction == IhomeReaction::Follow {
            v.is_followed
        } else {
            v.is_supported
        }
    };
    if current(&before) == Some(enabled) {
        return Ok(before);
    }
    if current(&before).is_none() {
        return Err(invalid());
    }
    if reaction == IhomeReaction::Support && !get_config(runtime).await?.support_enabled {
        return Err(UbaaError::new(
            ErrorCode::InvalidInput,
            ErrorKind::Input,
            false,
            "平台当前未开放支持功能",
        ));
    }
    let token = auth::ensure_token(runtime).await?;
    let generation = state.ihome.snapshot().0;
    let path = if reaction == IhomeReaction::Follow {
        "appeal_follow"
    } else {
        "appeal/appeal_praise"
    };
    let mut request = HttpRequest::post(
        runtime.url(&format!("{BASE}/{path}/{id}"))?,
        if reaction == IhomeReaction::Follow {
            b"{}".to_vec()
        } else {
            vec![]
        },
    )
    .with_header("Authorization", format!("Bearer {token}"));
    if reaction == IhomeReaction::Follow {
        request = request.with_header("Content-Type", "application/json");
    }
    // 切换仅提交一次；所有提交后失败均通过只读回查确认，不自动反向重放。
    let sent = runtime
        .request_non_idempotent_with_pre_send_check(request, |r| {
            auth::check_generation(r, generation)
        })
        .await;
    if let Err(error) = &sent
        && error.code != ErrorCode::OutcomeUnknown
    {
        return Err(error.clone());
    }
    if let Ok(response) = &sent
        && response.status == 401
    {
        state.ihome.clear();
    }
    match get_detail(runtime, id, false).await {
        Ok(after) if current(&after) == Some(enabled) => Ok(after),
        _ => {
            let error = UbaaError::outcome_unknown("操作结果未确认，请刷新诉求详情后核对");
            Err(match sent {
                Ok(response) => error.with_response(&response.body, Some(response.status)),
                Err(mut sent_error) => {
                    sent_error.message = error.message;
                    sent_error
                }
            })
        }
    }
}
