use super::*;
use serde_json::json;
use ubaa_core::facade::{
    FinanceIncome, FinancePrivateReimbursement, FinanceReimbursementStatus::*,
};

fn income() -> FinanceIncome {
    FinanceIncome {
        id: "internal-income".into(),
        recorded_date: Some("2026-03-20".into()),
        year: Some("2026".into()),
        month: Some("3".into()),
        project: Some("助研".into()),
        project_name: Some("项目甲".into()),
        project_code: Some("A01".into()),
        department: Some("示例学院".into()),
        description: None,
        amount_cents: Some(10000),
        tax_cents: Some(0),
        paid_cents: Some(-5),
        tax_rate: Some("0%".into()),
    }
}

fn reimbursement(
    status: FinanceReimbursementStatus,
    cents: Option<i64>,
) -> FinancePrivateReimbursement {
    FinancePrivateReimbursement {
        id: "internal-reimbursement".into(),
        voucher_date: None,
        voucher_number: Some("V01".into()),
        entry_number: "1".into(),
        summary: Some("差旅".into()),
        balance_cents: cents,
        status,
        status_text: None,
        counterparty: None,
        counterparty_bank: None,
    }
}

#[test]
fn 收入分项按分精确累加并区分零与未知() {
    let row = IncomeFact::from(income());
    assert_eq!(row.year_month.as_deref(), Some("2026-03"));
    assert_eq!(row.amount_yuan.as_deref(), Some("100.00"));
    assert_eq!(row.paid_yuan.as_deref(), Some("-0.05"));
    assert_eq!(row.tax_yuan.as_deref(), Some("0.00"));
    assert!(!json!(row).to_string().contains("internal"));
    let large = FinanceIncome {
        amount_cents: Some(i64::MAX),
        paid_cents: Some(i64::MIN),
        tax_cents: None,
        ..income()
    };
    let missing = IncomeFact::from(FinanceIncome {
        amount_cents: None,
        tax_cents: None,
        paid_cents: None,
        month: None,
        ..income()
    });
    assert!(missing.year_month.is_none());
    assert!(missing.amount_yuan.is_none());
    assert_eq!(
        IncomeSummary::summarize(std::slice::from_ref(&missing)).paid_total_yuan,
        None
    );
    assert_eq!(
        IncomeSummary::summarize(&[]).paid_total_yuan.as_deref(),
        Some("0.00")
    );
    let rows = [large.clone().into(), large.into(), missing, row];
    assert_eq!(
        json!(IncomeSummary::summarize(&rows)),
        json!({
            "count":4, "gross_total_yuan":"184467440737095616.14", "tax_total_yuan":"0.00",
            "paid_total_yuan":"-184467440737095516.21", "missing_amount_count":1,
            "missing_tax_count":3, "missing_paid_count":1
        })
    );
}

#[test]
fn 报销仅汇总成功且金额已知的记录() {
    let rows = [
        reimbursement(Failed, Some(999)),
        reimbursement(Unknown, Some(12345)),
        reimbursement(Success, None),
        reimbursement(Success, Some(35680)),
        reimbursement(Success, Some(-5)),
        reimbursement(Success, Some(0)),
    ]
    .map(ReimbursementFact::from);
    assert_eq!(rows[3].amount_yuan.as_deref(), Some("356.80"));
    assert_eq!(rows[4].amount_yuan.as_deref(), Some("-0.05"));
    assert_eq!(rows[5].amount_yuan.as_deref(), Some("0.00"));
    assert!(rows[2].amount_yuan.is_none());
    assert!(!json!(rows).to_string().contains("internal"));
    assert_eq!(
        json!(ReimbursementSummary::summarize(&rows)),
        json!({
            "total_count":6,"succeeded_count":4,"failed_count":1,"unknown_status_count":1,
            "missing_amount_count":1,"succeeded_total_yuan":"356.75"
        })
    );
    assert_eq!(
        ReimbursementSummary::summarize(&[])
            .succeeded_total_yuan
            .as_deref(),
        Some("0.00")
    );
    for n in 1..=3 {
        assert_eq!(
            ReimbursementSummary::summarize(&rows[..n]).succeeded_total_yuan,
            None
        );
    }
    let large = [i64::MAX, i64::MAX].map(|v| reimbursement(Success, Some(v)).into());
    assert_eq!(
        ReimbursementSummary::summarize(&large)
            .succeeded_total_yuan
            .as_deref(),
        Some("184467440737095516.14")
    );
}
