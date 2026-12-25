//! 财务明细只投影核账字段。收入和报销分别按整数分汇总。
use super::{CampusInfoPage, IncomeFact, IncomeSummary, ReimbursementFact, ReimbursementSummary};
use ubaa_core::facade::{FinanceIncome, FinancePrivateReimbursement, FinanceReimbursementStatus};

#[must_use]
pub fn format_yuan(cents: impl Into<i128>) -> String {
    let cents = cents.into();
    let n = cents.unsigned_abs();
    let sign = if cents < 0 { "-" } else { "" };
    format!("{sign}{}.{:02}", n / 100, n % 100)
}

impl From<FinanceIncome> for IncomeFact {
    fn from(row: FinanceIncome) -> Self {
        Self {
            date: row.recorded_date,
            year_month: row
                .year
                .zip(row.month)
                .filter(|(year, month)| !year.is_empty() && !month.is_empty())
                .map(|(year, month)| format!("{year}-{month:0>2}")),
            project: row.project,
            project_name: row.project_name,
            project_code: row.project_code,
            department: row.department,
            description: row.description,
            amount_yuan: row.amount_cents.map(format_yuan),
            tax_yuan: row.tax_cents.map(format_yuan),
            paid_yuan: row.paid_cents.map(format_yuan),
            tax_rate: row.tax_rate,
        }
    }
}

impl From<FinancePrivateReimbursement> for ReimbursementFact {
    fn from(row: FinancePrivateReimbursement) -> Self {
        Self {
            voucher_date: row.voucher_date,
            voucher_number: row.voucher_number,
            entry_number: row.entry_number,
            summary: row.summary,
            amount_yuan: row.balance_cents.map(format_yuan),
            status: row.status,
            status_text: row.status_text,
            counterparty: row.counterparty,
            counterparty_bank: row.counterparty_bank,
        }
    }
}

#[derive(Default)]
struct Total {
    cents: i128,
    missing: usize,
}

impl Total {
    fn add(&mut self, amount: Option<&str>) {
        // 明细和筛选后的子集使用同一两位小数格式，去掉小数点即为带符号的分。
        let cents = amount.and_then(|text| {
            let (_, fraction) = text.split_once('.')?;
            if fraction.len() != 2 || !fraction.bytes().all(|byte| byte.is_ascii_digit()) {
                return None;
            }
            text.replace('.', "").parse::<i64>().ok()
        });
        if let Some(value) = cents {
            self.cents += i128::from(value);
        } else {
            self.missing += 1;
        }
    }

    fn amount(&self, known: bool) -> Option<String> {
        known.then(|| format_yuan(self.cents))
    }
}

impl IncomeSummary {
    #[must_use]
    pub fn summarize(rows: &[IncomeFact]) -> Self {
        let count = rows.len();
        let mut gross = Total::default();
        let mut tax = Total::default();
        let mut paid = Total::default();
        for row in rows {
            gross.add(row.amount_yuan.as_deref());
            tax.add(row.tax_yuan.as_deref());
            paid.add(row.paid_yuan.as_deref());
        }
        Self {
            count,
            gross_total_yuan: gross.amount(count == 0 || gross.missing < count),
            tax_total_yuan: tax.amount(count == 0 || tax.missing < count),
            paid_total_yuan: paid.amount(count == 0 || paid.missing < count),
            missing_amount_count: gross.missing,
            missing_tax_count: tax.missing,
            missing_paid_count: paid.missing,
        }
    }
}

impl ReimbursementSummary {
    #[must_use]
    pub fn summarize(rows: &[ReimbursementFact]) -> Self {
        let mut succeeded_count = 0;
        let mut failed_count = 0;
        let mut unknown_status_count = 0;
        let mut total = Total::default();
        for row in rows {
            match row.status {
                FinanceReimbursementStatus::Success => {
                    succeeded_count += 1;
                    total.add(row.amount_yuan.as_deref());
                }
                FinanceReimbursementStatus::Failed => failed_count += 1,
                FinanceReimbursementStatus::Unknown => unknown_status_count += 1,
            }
        }
        Self {
            total_count: rows.len(),
            succeeded_count,
            failed_count,
            unknown_status_count,
            missing_amount_count: total.missing,
            succeeded_total_yuan: total.amount(rows.is_empty() || succeeded_count > total.missing),
        }
    }
}

impl CampusInfoPage {
    /// 先筛选核账字段，再汇总全部匹配记录。分页只影响展示的明细。
    pub fn select_finance(&mut self, query: Option<&str>) {
        let query = query.unwrap_or_default().trim().to_lowercase();
        if let Some(rows) = &mut self.finance
            && (!query.is_empty() || self.finance_summary.is_none())
        {
            if !query.is_empty() {
                rows.retain(|row| matches_query(row, &query));
            }
            self.finance_summary = Some(IncomeSummary::summarize(rows));
        }
        if let Some(rows) = &mut self.reimbursements
            && (!query.is_empty() || self.reimbursements_summary.is_none())
        {
            if !query.is_empty() {
                rows.retain(|row| matches_query(row, &query));
            }
            self.reimbursements_summary = Some(ReimbursementSummary::summarize(rows));
        }
    }
}

fn matches_query(row: &impl serde::Serialize, query: &str) -> bool {
    serde_json::json!(row).as_object().is_some_and(|fields| {
        fields
            .values()
            .filter_map(serde_json::Value::as_str)
            .any(|value| value.to_lowercase().contains(query))
    })
}

#[cfg(test)]
mod tests;
