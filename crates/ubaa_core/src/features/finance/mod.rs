//! 财务收入读取与完整分页。
mod auth;
mod parser;
#[cfg(test)]
mod tests;
use crate::domain::{FinanceIncomes, FinancePrivateReimbursements};
use crate::error::{ErrorCode, Result};
use crate::ports::HttpRequest;
use crate::runtime::ClientRuntime;

use parser::failure;

pub(crate) async fn incomes(runtime: &mut ClientRuntime) -> Result<FinanceIncomes> {
    for attempt in 0..2 {
        let result = read_all(runtime).await;
        if let Err(error) = &result
            && error.code == ErrorCode::AuthenticationRequired
        {
            if !error.is_business_authentication() {
                runtime.feature_state().finance.clear();
            }
            if attempt == 0 {
                continue;
            }
        }
        return result;
    }
    Err(failure("finance_login", "recovery_exhausted"))
}
async fn read_all(runtime: &mut ClientRuntime) -> Result<FinanceIncomes> {
    let credential = auth::ensure(runtime).await?;
    let generation = runtime.feature_state().finance.generation();
    let expected = runtime.url("https://chaxun.icw.buaa.edu.cn/api-zhcx/getStudentSRCX")?;
    let mut entries = Vec::new();
    let mut ids = std::collections::HashSet::new();
    let mut expected_total = None;
    let mut page = 1_u32;
    loop {
        let body = serde_json::json!({"userId":credential.user,"currentPage":page,"limit":100})
            .to_string()
            .into_bytes();
        let request = HttpRequest::post(&expected, body)
            .with_header("Content-Type", "application/json")
            .with_header(
                "Authorization",
                format!("Bearer {}", credential.token.expose_secret()),
            );
        let response = runtime
            .request_with_pre_send_check(request, |r| auth::check(r, generation))
            .await?;
        auth::check_response(runtime, &response, &expected, generation)?;
        if response.status == 401 {
            runtime
                .feature_state()
                .finance
                .clear_credential_if_matches(&credential);
            return Err(crate::error::UbaaError::new(
                ErrorCode::AuthenticationRequired,
                crate::error::ErrorKind::Authentication,
                false,
                "财务登录已失效",
            )
            .with_business_authentication());
        }
        if response.status != 200 {
            return Err(failure("income_page", "http_status_invalid")
                .with_response(&response.body, Some(response.status)));
        }
        let (rows, total) = parser::envelope(&response.body, "income_page")
            .and_then(|v| parser::page(&v))
            .inspect_err(|error| {
                if error.is_business_authentication() {
                    runtime
                        .feature_state()
                        .finance
                        .clear_credential_if_matches(&credential);
                }
            })
            .map_err(|e| e.with_business_response(&response.body, Some(response.status), "code"))?;
        if expected_total.is_some_and(|previous| previous != total) || rows.len() > 100 {
            return Err(failure(
                "income_pagination",
                "total_changed_or_page_oversized",
            ));
        }
        expected_total = Some(total);
        let empty = rows.is_empty();
        for row in rows {
            let entry = parser::income(&row).map_err(|e| {
                e.with_business_response(&response.body, Some(response.status), "code")
            })?;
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
    for attempt in 0..2 {
        let result = read_all_private_reimbursements(runtime).await;
        if let Err(error) = &result
            && error.code == ErrorCode::AuthenticationRequired
        {
            if !error.is_business_authentication() {
                runtime.feature_state().finance.clear();
            }
            if attempt == 0 {
                continue;
            }
        }
        return result;
    }
    Err(failure("finance_login", "recovery_exhausted"))
}

fn private_reimbursement_query(start: &str, today: &str, page: u32) -> Vec<u8> {
    serde_json::json!({
        "pageId": "X122102",
        "moduleId": "1",
        "groupId": "1",
        "startDate": start,
        "endDate": today,
        "symbol": ">=",
        "je": 0,
        "jyzt": "6",
        "jyztmc": "成功",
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
    let generation = runtime.feature_state().finance.generation();
    let expected = runtime.url("https://chaxun.icw.buaa.edu.cn/api-zhcx/bxkxx/getBxkdsList")?;
    let today = crate::time::shanghai_compact_date(std::time::SystemTime::now());
    let start = format!("{}0101", &today[..4]);
    let mut entries = Vec::new();
    let mut ids = std::collections::HashSet::new();
    let mut expected_total = None;
    let mut page = 1_u32;
    loop {
        let body = private_reimbursement_query(&start, &today, page);
        let request = HttpRequest::post(&expected, body)
            .with_header("Content-Type", "application/json")
            .with_header(
                "Authorization",
                format!("Bearer {}", credential.token.expose_secret()),
            );
        let response = runtime
            .request_with_pre_send_check(request, |r| auth::check(r, generation))
            .await?;
        auth::check_response(runtime, &response, &expected, generation)?;
        if response.status == 401 {
            runtime
                .feature_state()
                .finance
                .clear_credential_if_matches(&credential);
            return Err(crate::error::UbaaError::new(
                ErrorCode::AuthenticationRequired,
                crate::error::ErrorKind::Authentication,
                false,
                "财务登录已失效",
            )
            .with_business_authentication());
        }
        if response.status != 200 {
            return Err(failure("private_reimbursement_page", "http_status_invalid")
                .with_response(&response.body, Some(response.status)));
        }
        let (rows, total) = parser::envelope(&response.body, "private_reimbursement_page")
            .and_then(|value| parser::private_reimbursement_page(&value))
            .inspect_err(|error| {
                if error.is_business_authentication() {
                    runtime
                        .feature_state()
                        .finance
                        .clear_credential_if_matches(&credential);
                }
            })
            .map_err(|error| {
                error.with_business_response(&response.body, Some(response.status), "code")
            })?;
        if expected_total.is_some_and(|previous| previous != total) || rows.len() > 100 {
            return Err(failure(
                "private_reimbursement_pagination",
                "total_changed_or_page_oversized",
            ));
        }
        expected_total = Some(total);
        let empty = rows.is_empty();
        for row in rows {
            let entry = parser::private_reimbursement(&row).map_err(|error| {
                error.with_business_response(&response.body, Some(response.status), "code")
            })?;
            if !ids.insert(entry.id.clone()) {
                return Err(failure(
                    "private_reimbursement_pagination",
                    "record_duplicate",
                ));
            }
            entries.push(entry);
        }
        if entries.len() == total {
            return Ok(FinancePrivateReimbursements {
                entries,
                total: u32::try_from(total).map_err(|_| {
                    failure("private_reimbursement_pagination", "total_out_of_range")
                })?,
            });
        }
        if empty || entries.len() > total {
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
