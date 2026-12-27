//! 财务收入读取与完整分页。
mod auth;
mod parser;
#[cfg(test)]
mod tests;
use crate::domain::{FinanceIncomes, FinancePrivateReimbursements};
use crate::error::{Result, UbaaError};
use crate::internal::route_state::FinanceCredential;
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;

use parser::failure;

async fn with_finance_recovery<T>(
    runtime: &mut ClientRuntime,
    read: impl AsyncFn(&mut ClientRuntime) -> Result<T>,
) -> Result<T> {
    match read(runtime).await {
        Err(error) if error.is_business_authentication() => read(runtime).await,
        result => result,
    }
}

async fn request_page(
    runtime: &mut ClientRuntime,
    credential: &FinanceCredential,
    expected: &str,
    body: Vec<u8>,
    stage: &'static str,
) -> Result<(HttpResponse, serde_json::Value)> {
    let request = HttpRequest::post(expected, body)
        .with_header("Content-Type", "application/json")
        .with_header(
            "Authorization",
            format!("Bearer {}", credential.token.expose_secret()),
        );
    let response = runtime
        .request_with_pre_send_check(request, |r| auth::check(r, credential.generation))
        .await?;
    auth::check_response(runtime, &response, expected, credential.generation)?;
    let data = match response.status {
        200 => parser::envelope(&response.body, stage)
            .map_err(|error| error.with_http_status(response.status)),
        401 => Err(UbaaError::authentication_required("财务登录已失效")
            .with_http_status(response.status)
            .with_business_authentication()),
        _ => {
            return Err(failure(stage, "http_status_invalid")
                .with_response(&response.body, Some(response.status)));
        }
    }
    .inspect_err(|error| {
        if error.is_business_authentication() {
            runtime
                .feature_state()
                .finance
                .clear_credential_if_matches(credential);
        }
    })?;
    Ok((response, data))
}

pub(crate) async fn incomes(runtime: &mut ClientRuntime) -> Result<FinanceIncomes> {
    with_finance_recovery(runtime, read_all_incomes).await
}

async fn read_all_incomes(runtime: &mut ClientRuntime) -> Result<FinanceIncomes> {
    let credential = auth::ensure(runtime).await?;
    let expected = runtime.url("https://chaxun.icw.buaa.edu.cn/api-zhcx/getStudentSRCX")?;
    let mut entries = Vec::new();
    let mut ids = std::collections::HashSet::new();
    let mut expected_total = None;
    let mut page = 1_u32;
    loop {
        let body = serde_json::json!({"userId":credential.user,"currentPage":page,"limit":100})
            .to_string()
            .into_bytes();
        let (response, data) =
            request_page(runtime, &credential, &expected, body, "income_page").await?;
        let with_response = |error: UbaaError| {
            error.with_business_response(&response.body, Some(response.status), "code")
        };
        let (rows, total) = parser::page(&data).map_err(with_response)?;
        if expected_total.is_some_and(|previous| previous != total) || rows.len() > 100 {
            return Err(failure(
                "income_pagination",
                "total_changed_or_page_oversized",
            ));
        }
        expected_total = Some(total);
        let empty = rows.is_empty();
        for row in rows {
            let entry = parser::income(&row).map_err(with_response)?;
            if !ids.insert(entry.id.clone()) {
                return Err(failure("income_pagination", "record_duplicate"));
            }
            entries.push(entry);
        }
        if entries.len() == total {
            return Ok(FinanceIncomes {
                entries,
                total: u32::try_from(total)
                    .map_err(|_| failure("income_pagination", "total_out_of_range"))?,
            });
        }
        if empty || entries.len() > total {
            return Err(failure("income_pagination", "page_incomplete"));
        }
        page = page
            .checked_add(1)
            .ok_or_else(|| failure("income_pagination", "page_overflow"))?;
    }
}

pub(crate) async fn private_reimbursements(
    runtime: &mut ClientRuntime,
) -> Result<FinancePrivateReimbursements> {
    with_finance_recovery(runtime, read_all_private_reimbursements).await
}

fn private_reimbursement_query(page: u32) -> Vec<u8> {
    serde_json::json!({
        "pageId": "X122102",
        "moduleId": "1",
        "groupId": "1",
        "startDate": "",
        "endDate": "",
        "symbol": ">=",
        "je": 0,
        "jyzt": "",
        "jyztmc": "",
        "lkdw": "",
        "currentPage": page,
        "limit": 100,
    })
    .to_string()
    .into_bytes()
}

async fn read_all_private_reimbursements(
    runtime: &mut ClientRuntime,
) -> Result<FinancePrivateReimbursements> {
    let credential = auth::ensure(runtime).await?;
    let expected = runtime.url("https://chaxun.icw.buaa.edu.cn/api-zhcx/bxkxx/getBxkdsList")?;
    let mut parsed_entries = Vec::new();
    let mut expected_total = None;
    let mut page = 1_u32;
    loop {
        let body = private_reimbursement_query(page);
        let (response, data) = request_page(
            runtime,
            &credential,
            &expected,
            body,
            "private_reimbursement_page",
        )
        .await?;
        let with_response = |error: UbaaError| {
            error.with_business_response(&response.body, Some(response.status), "code")
        };
        let (rows, total) = parser::private_reimbursement_page(&data).map_err(with_response)?;
        if expected_total.is_some_and(|previous| previous != total) || rows.len() > 100 {
            return Err(failure(
                "private_reimbursement_pagination",
                "total_changed_or_page_oversized",
            ));
        }
        expected_total = Some(total);
        let empty = rows.is_empty();
        for row in rows {
            let parsed = parser::private_reimbursement_row(&row).map_err(with_response)?;
            let expected_rn = parsed_entries.len() + 1;
            if parsed.row_number != expected_rn {
                return Err(failure(
                    "private_reimbursement_pagination",
                    "row_number_out_of_sequence",
                ));
            }
            parsed_entries.push(parsed);
        }
        if parsed_entries.len() == total {
            let entries = parser::finalize_private_reimbursements(parsed_entries);
            return Ok(FinancePrivateReimbursements {
                entries,
                total: u32::try_from(total).map_err(|_| {
                    failure("private_reimbursement_pagination", "total_out_of_range")
                })?,
            });
        }
        if empty || parsed_entries.len() > total {
            return Err(failure(
                "private_reimbursement_pagination",
                "page_incomplete",
            ));
        }
        page = page
            .checked_add(1)
            .ok_or_else(|| failure("private_reimbursement_pagination", "page_overflow"))?;
    }
}
