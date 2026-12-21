use crate::common::assert_cli_schema;
use ubaa_cli::command::{CliFeature, ResolvedRoutedJsonMeta, RoutedJsonEnvelope};
use ubaa_core::facade::{ConnectionMode, FinanceIncome, FinanceIncomes};
fn finance_incomes() -> FinanceIncomes {
    let populated = FinanceIncome {
        id: "synthetic-income-present".into(),
        project: Some("合成发放项目".into()),
        description: None,
        department: Some("示例学院".into()),
        project_code: Some("SYNTH-PROJECT-01".into()),
        project_name: Some("合成项目名称".into()),
        amount_cents: Some(10000),
        tax_cents: Some(0),
        paid_cents: Some(10000),
        tax_rate: None,
        recorded_date: None,
        year: None,
        month: None,
    };
    let missing = FinanceIncome {
        id: "synthetic-income-missing".into(),
        department: None,
        project_code: None,
        project_name: None,
        ..populated.clone()
    };
    FinanceIncomes {
        entries: vec![populated, missing],
        total: 2,
    }
}

#[test]
fn 财务投影保留部门和可空项目字段() {
    let output = RoutedJsonEnvelope::success(
        finance_incomes(),
        ResolvedRoutedJsonMeta::explicit(CliFeature::Finance, ConnectionMode::Direct),
    );
    let value = serde_json::to_value(output).unwrap();
    assert_cli_schema(&value);
    let entries = value["data"]["entries"].as_array().unwrap();
    assert_eq!(entries.len(), 2);
    for (key, expected) in [
        ("department", "示例学院"),
        ("projectCode", "SYNTH-PROJECT-01"),
        ("projectName", "合成项目名称"),
    ] {
        assert_eq!(entries[0][key], expected);
        assert_eq!(entries[1].get(key), Some(&serde_json::Value::Null));
    }
}
