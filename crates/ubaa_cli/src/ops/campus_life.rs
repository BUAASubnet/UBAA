use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::{path::PathBuf, sync::Arc};
use ubaa_core::facade::{self as core, RecoveryTarget};

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        portal.profile, ["portal", "profile"], "查询门户身份和学院", SchoolRead, false, Some(RecoveryTarget::Portal), portal_profile;
        portal.metrics, ["portal", "metrics"], "查询校园账户指标", SchoolRead, false, Some(RecoveryTarget::Portal), portal_metrics;
        network.usage, ["network", "usage"], "查询校园网流量", SchoolRead, false, Some(RecoveryTarget::Network), network_usage;
        dormitory.info, ["dormitory", "info"], "查宿舍位置和房间，电量另查 electricity", SchoolRead, false, Some(RecoveryTarget::Dormitory), dormitory_info;
        dormitory.electricity, ["dormitory", "electricity"], "查宿舍空调与照明电表的余量、单价和预估电费", SchoolRead, false, Some(RecoveryTarget::Dormitory), dormitory_electricity;
        dormitory.snapshot, ["dormitory", "snapshot"], "查询宿舍与电表快照", SchoolRead, false, Some(RecoveryTarget::Dormitory), dormitory_snapshot;
        finance.incomes, ["finance", "incomes"], "查学生收入，与报销款分开统计", SchoolRead, false, Some(RecoveryTarget::Finance), finance_incomes;
        finance.reimbursements, ["finance", "reimbursements"], "查报销记录，合计时只计成功且金额已知的款项", SchoolRead, false, Some(RecoveryTarget::Finance), finance_reimbursements;
        health_cloud.page, ["health-cloud", "page"], "查询健康云体测成绩", SchoolRead, false, Some(RecoveryTarget::HealthCloud), health_cloud_page;
        webpage.fetch, ["webpage", "fetch"], "读取或保存校园网页，遇站外跳转返回跳转信息", SchoolReadNoRetry, false, None, webpage_fetch, writes_local;
    );
}

async fn portal_profile(ctx: Context, _: Empty) -> Output<core::PortalProfile> {
    ctx.run_routed_read(|client| async move { Box::pin(client.portal_profile()).await })
        .await
}

async fn portal_metrics(ctx: Context, _: Empty) -> Output<core::CampusMetrics> {
    ctx.run_routed_read(|client| async move { Box::pin(client.campus_metrics()).await })
        .await
}

async fn network_usage(ctx: Context, _: Empty) -> Output<core::NetworkUsage> {
    ctx.run_routed_read(|client| async move { Box::pin(client.network_usage()).await })
        .await
}

async fn dormitory_info(ctx: Context, _: Empty) -> Output<core::DormitoryInfo> {
    ctx.run_routed_read(|client| async move { Box::pin(client.dormitory_info()).await })
        .await
}

async fn dormitory_electricity(ctx: Context, _: Empty) -> Output<core::ElectricityMeters> {
    ctx.run_routed_read(|client| async move { Box::pin(client.dormitory_meters()).await })
        .await
}

async fn dormitory_snapshot(ctx: Context, _: Empty) -> Output<core::DormitorySnapshot> {
    ctx.run_routed_read(|client| async move { Box::pin(client.dormitory_snapshot()).await })
        .await
}

async fn finance_incomes(ctx: Context, _: Empty) -> Output<core::FinanceIncomes> {
    ctx.run_routed_read(|client| async move { Box::pin(client.finance_incomes()).await })
        .await
}

async fn finance_reimbursements(
    ctx: Context,
    _: Empty,
) -> Output<core::FinancePrivateReimbursements> {
    ctx.run_routed_read(
        |client| async move { Box::pin(client.finance_private_reimbursements()).await },
    )
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct HealthPage {
    /// 先省略以查年份，再传对应的 `years[].key`。
    year: Option<String>,
}

#[derive(Serialize, JsonSchema)]
struct HealthOutput {
    #[schemars(with = "Vec<Year>")]
    years: Vec<core::HealthCloudYear>,
    selected_year: Option<String>,
    #[schemars(with = "Option<Report>")]
    report: Option<core::HealthCloudReport>,
}

#[derive(JsonSchema)]
#[allow(dead_code)]
struct Year {
    year: u16,
    key: String,
}

#[derive(JsonSchema)]
#[allow(dead_code)]
struct Report {
    height_cm: Option<f64>,
    weight_kg: Option<f64>,
    lung_ml: Option<f64>,
    reach_cm: Option<f64>,
    events: Vec<Event>,
}

#[derive(JsonSchema)]
#[allow(dead_code)]
struct Event {
    name: String,
    result: Option<String>,
    score: Option<f64>,
    grade: Option<String>,
}

async fn health_cloud_page(ctx: Context, input: HealthPage) -> Output<HealthOutput> {
    let result = ctx
        .run_routed_read(|client| {
            let input = &input;
            async move { Box::pin(client.health_cloud_page(input.year.as_deref())).await }
        })
        .await?;
    Ok(OpSuccess {
        data: HealthOutput {
            years: result.data.years,
            selected_year: result.data.selected_year,
            report: result.data.report,
        },
        route_meta: result.route_meta,
        partial_error: result.partial_error,
    })
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Webpage {
    /// 要读取的校园网页地址。
    url: String,
    /// 直接写入本机文件，已有内容会被覆盖。
    output_path: Option<PathBuf>,
}

#[derive(Serialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case")]
enum WebpageOutput {
    Page {
        final_url: String,
        status: u16,
        content_type: Option<String>,
        bytes: usize,
        #[serde(skip_serializing_if = "Option::is_none")]
        saved_path: Option<PathBuf>,
        #[serde(skip_serializing_if = "Option::is_none")]
        text: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        body_base64: Option<String>,
    },
    ExternalRedirect {
        url: String,
    },
}

fn page_output(
    outcome: core::CampusWebpageOutcome,
    saved_path: Option<PathBuf>,
) -> Result<WebpageOutput, OpError> {
    match outcome {
        core::CampusWebpageOutcome::ExternalRedirect { url } => {
            Ok(WebpageOutput::ExternalRedirect { url })
        }
        core::CampusWebpageOutcome::Page {
            final_url,
            status,
            content_type,
            body,
        } => {
            let bytes = body.len();
            let (text, body_base64) = if let Some(path) = &saved_path {
                std::fs::write(path, body).map_err(|_| OpError::internal("无法保存校园网页"))?;
                (None, None)
            } else {
                match String::from_utf8(body) {
                    Ok(text) if !text.contains('\0') => (Some(text), None),
                    Ok(binary) => (None, Some(STANDARD.encode(binary))),
                    Err(binary) => (None, Some(STANDARD.encode(binary.as_bytes()))),
                }
            };
            Ok(WebpageOutput::Page {
                final_url,
                status,
                content_type,
                bytes,
                saved_path,
                text,
                body_base64,
            })
        }
    }
}

async fn webpage_fetch(ctx: Context, input: Webpage) -> Output<WebpageOutput> {
    let url = input.url.as_str();
    let result = ctx
        .run_routed_read(|client| async move { Box::pin(client.fetch_campus_webpage(url)).await })
        .await?;
    Ok(OpSuccess {
        data: page_output(result.data, input.output_path)?,
        route_meta: result.route_meta,
        partial_error: result.partial_error,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn 校园网页正文仅返回一种表示且保留原始字节() {
        let page = |body| core::CampusWebpageOutcome::Page {
            final_url: "示例".into(),
            status: 200,
            content_type: None,
            body,
        };
        let text = json!(page_output(page("校园".as_bytes().to_vec()), None).unwrap());
        assert_eq!(text["text"], "校园");
        assert_eq!(text["bytes"], 6);
        assert!(text.get("body_base64").is_none());
        let binary = json!(page_output(page(vec![255, 0]), None).unwrap());
        assert_eq!(binary["body_base64"], "/wA=");
        assert!(binary.get("text").is_none());
        let dir = ubaa_test_support::test_temp_dir("webpage_output").unwrap();
        let path = dir.join("page.bin");
        let file = json!(page_output(page(vec![255, 0]), Some(path.clone())).unwrap());
        assert_eq!(file["saved_path"], json!(path));
        assert!(file.get("text").is_none() && file.get("body_base64").is_none());
        assert_eq!(std::fs::read(&path).unwrap(), [255, 0]);
        let redirect = core::CampusWebpageOutcome::ExternalRedirect {
            url: "外部".into()
        };
        assert_eq!(
            json!(page_output(redirect, Some(path.clone())).unwrap()),
            json!({"kind":"external_redirect","url":"外部"})
        );
        assert_eq!(std::fs::read(path).unwrap(), [255, 0]);
    }
}
