//! 财务收入的最小展示投影，不包含银行卡、证件或认证材料。
use serde::{Deserialize, Serialize};
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FinanceIncome {
    pub id: String,
    pub project: Option<String>,
    pub description: Option<String>,
    /// 上游部门名称，缺失保持未知。
    pub department: Option<String>,
    /// 上游项目编号，缺失保持未知。
    pub project_code: Option<String>,
    /// 上游项目名称，缺失保持未知。
    pub project_name: Option<String>,
    pub amount_cents: Option<i64>,
    pub tax_cents: Option<i64>,
    pub paid_cents: Option<i64>,
    /// 上游百分比展示值，缺失时保持未知。
    pub tax_rate: Option<String>,
    pub recorded_date: Option<String>,
    pub year: Option<String>,
    pub month: Option<String>,
}
impl std::fmt::Debug for FinanceIncome {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("FinanceIncome([已隐藏])")
    }
}
/// 完整读取本次接口返回范围，不声明银行到账或全部历史覆盖。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FinanceIncomes {
    pub entries: Vec<FinanceIncome>,
    pub total: u32,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum FinanceReimbursementStatus {
    Success,
    Failed,
    Unknown,
}

/// 报销款对私查询的可见投影，报销金额不计入学生收入。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FinancePrivateReimbursement {
    pub id: String,
    pub voucher_date: Option<String>,
    pub voucher_number: Option<String>,
    pub entry_number: String,
    pub summary: Option<String>,
    pub balance_cents: Option<i64>,
    pub counterparty: Option<String>,
    pub counterparty_bank: Option<String>,
    pub status: FinanceReimbursementStatus,
    pub status_text: Option<String>,
}
impl std::fmt::Debug for FinancePrivateReimbursement {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("FinancePrivateReimbursement([已隐藏])")
    }
}

/// 本次查询范围的完整报销款对私记录；与学生收入保持独立口径。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FinancePrivateReimbursements {
    pub entries: Vec<FinancePrivateReimbursement>,
    pub total: u32,
}
