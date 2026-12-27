//! 财务查询的人类可读投影，金额使用整数分格式化。
use std::io::{self, Write};
use ubaa_core::facade::{FinanceIncomes, FinancePrivateReimbursements, FinanceReimbursementStatus};
use ubaa_tools::backend::format_yuan;

fn money(cents: Option<i64>) -> String {
    cents.map_or_else(|| "未知".into(), format_yuan)
}

pub(super) fn write_incomes(out: &mut impl Write, data: &FinanceIncomes) -> io::Result<()> {
    writeln!(out, "收入记录：{} 笔", data.total)?;
    for row in &data.entries {
        writeln!(
            out,
            "{} | {} | {} | 应发 {} 元 | 税额 {} 元 | 实发 {} 元 | 部门 {} | 项目编号 {} | 项目名称 {}",
            row.recorded_date.as_deref().unwrap_or("未知日期"),
            row.project.as_deref().unwrap_or("未提供项目"),
            row.description.as_deref().unwrap_or(""),
            money(row.amount_cents),
            money(row.tax_cents),
            money(row.paid_cents),
            row.department.as_deref().unwrap_or("未知"),
            row.project_code.as_deref().unwrap_or("未知"),
            row.project_name.as_deref().unwrap_or("未知")
        )?;
    }
    Ok(())
}

pub(super) fn write_reimbursements(
    out: &mut impl Write,
    data: &FinancePrivateReimbursements,
) -> io::Result<()> {
    writeln!(out, "报销记录：{} 笔", data.total)?;
    for row in &data.entries {
        let status = match row.status {
            FinanceReimbursementStatus::Success => "成功",
            FinanceReimbursementStatus::Failed => "失败",
            FinanceReimbursementStatus::Unknown => "未知",
        };
        writeln!(
            out,
            "凭证日期 {} | 状态 {status} | 报销金额 {} 元 | 摘要 {} | 凭证编号 {} | 分录编号 {} | 对方单位 {} | 对方银行 {}",
            row.voucher_date.as_deref().unwrap_or("未知"),
            money(row.balance_cents),
            row.summary.as_deref().unwrap_or("未知"),
            row.voucher_number.as_deref().unwrap_or("未知"),
            row.entry_number,
            row.counterparty.as_deref().unwrap_or("未知"),
            row.counterparty_bank.as_deref().unwrap_or("未知"),
        )?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use ubaa_core::facade::{FinanceIncome, FinancePrivateReimbursement};

    #[test]
    fn 收入明细展示部门项目和精确金额并保留未知值() {
        let row = FinanceIncome {
            id: "internal-income".into(),
            project: Some("助研".into()),
            description: Some("三月".into()),
            department: Some("示例学院".into()),
            project_code: Some("SYNTH-PROJECT-01".into()),
            project_name: Some("合成项目名称".into()),
            amount_cents: Some(10000),
            tax_cents: Some(0),
            paid_cents: Some(10000),
            recorded_date: Some("2026-03-20".into()),
            tax_rate: None,
            year: None,
            month: None,
        };
        let missing = FinanceIncome {
            department: None,
            project_code: None,
            project_name: None,
            paid_cents: None,
            ..row.clone()
        };
        let mut out = Vec::new();
        write_incomes(
            &mut out,
            &FinanceIncomes {
                entries: vec![row, missing],
                total: 2,
            },
        )
        .unwrap();
        let out = String::from_utf8(out).unwrap();
        assert!(out.starts_with("收入记录：2 笔"));
        assert!(!out.contains("查询路线"));
        assert!(out.contains("部门 示例学院 | 项目编号 SYNTH-PROJECT-01 | 项目名称 合成项目名称"));
        assert!(out.contains("实发 未知 元 | 部门 未知 | 项目编号 未知 | 项目名称 未知"));
        assert!(out.contains("应发 100.00 元 | 税额 0.00 元 | 实发 100.00 元"));
    }

    #[test]
    fn 报销明细展示凭证状态与对方信息() {
        use FinanceReimbursementStatus::{Failed, Success, Unknown};
        let entries = [(Success, Some(35680)), (Failed, Some(-5)), (Unknown, None)].map(
            |(status, balance_cents)| FinancePrivateReimbursement {
                id: "internal-reimbursement".into(),
                voucher_date: Some("2026-03-20".into()),
                voucher_number: Some("V01".into()),
                entry_number: "2".into(),
                balance_cents,
                status,
                summary: Some("差旅".into()),
                counterparty: Some("示例单位".into()),
                counterparty_bank: Some("示例银行".into()),
                status_text: None,
            },
        );
        let mut out = Vec::new();
        write_reimbursements(
            &mut out,
            &FinancePrivateReimbursements {
                entries: entries.into(),
                total: 3,
            },
        )
        .unwrap();
        let out = String::from_utf8(out).unwrap();
        assert!(out.starts_with("报销记录：3 笔"));
        assert!(!out.contains("查询路线"));
        assert!(out.contains("凭证日期 2026-03-20 | 状态 成功 | 报销金额 356.80 元"));
        assert!(out.contains(
            "摘要 差旅 | 凭证编号 V01 | 分录编号 2 | 对方单位 示例单位 | 对方银行 示例银行"
        ));
        assert!(out.contains("状态 失败 | 报销金额 -0.05 元"));
        assert!(out.contains("状态 未知 | 报销金额 未知 元"));
    }
}
