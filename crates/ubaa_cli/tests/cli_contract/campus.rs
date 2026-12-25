use crate::common::assert_cli_schema;
use ubaa_cli::command::{CliFeature, ResolvedRoutedJsonMeta, RoutedJsonEnvelope};
use ubaa_core::facade::{
    ConnectionMode, DormitoryInfo, ElectricityMeter, ElectricityMeters, FinanceIncome,
    FinanceIncomes, FinancePrivateReimbursement, FinancePrivateReimbursements,
    FinanceReimbursementStatus, MeterKind,
};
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
    assert_eq!(value["schemaVersion"], 27);
    assert_eq!(value["meta"]["feature"], "finance");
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

#[test]
fn 报销信封保留路线与整数分并符合版本27() {
    let data = FinancePrivateReimbursements {
        total: 1,
        entries: vec![FinancePrivateReimbursement {
            id: "synthetic".into(),
            voucher_date: Some("2026-03-23".into()),
            voucher_number: Some("V01".into()),
            entry_number: "2".into(),
            summary: Some("差旅".into()),
            balance_cents: Some(35680),
            counterparty: None,
            counterparty_bank: None,
            status: FinanceReimbursementStatus::Success,
            status_text: Some("成功".into()),
        }],
    };
    let output = RoutedJsonEnvelope::success(
        data,
        ResolvedRoutedJsonMeta::explicit(CliFeature::Finance, ConnectionMode::Direct),
    );
    let value = serde_json::to_value(output).unwrap();
    assert_cli_schema(&value);
    assert_eq!(value["schemaVersion"], 27);
    assert_eq!(value["meta"]["feature"], "finance");
    assert_eq!(value["meta"]["resolvedRoute"], "direct");
    let row = &value["data"]["entries"][0];
    assert_eq!(row["balanceCents"], 35680);
    assert_eq!(row["status"], "success");
    assert_eq!(row["entryNumber"], "2");
}

#[test]
fn 宿舍位置与电表信封分别符合内置json_schema() {
    let info = DormitoryInfo {
        campus: "沙河校区".into(),
        area: "沙河公寓区".into(),
        building: "沙河3号公寓".into(),
        floor: "4".into(),
        room: "401".into(),
        bed: "2".into(),
        bed_code: "SH-3-401-2".into(),
    };
    let info_output = RoutedJsonEnvelope::success(
        info,
        ResolvedRoutedJsonMeta::explicit(CliFeature::Dormitory, ConnectionMode::Direct),
    );
    let info_value = serde_json::to_value(info_output).unwrap();
    assert_cli_schema(&info_value);
    assert_eq!(info_value["meta"]["feature"], "dormitory");
    assert_eq!(info_value["data"]["bedCode"], "SH-3-401-2");
    assert!(info_value["data"].get("meters").is_none());

    let meters = ElectricityMeters {
        meters: vec![ElectricityMeter {
            kind: MeterKind::AirConditioning,
            id: 1001,
            meter_no: "M-1001".into(),
            address: "沙河3号公寓401空调".into(),
            remaining_kwh: 86.5,
            unit_price_ten_thousandths: 4883,
            reference_amount_cents: 4224,
            reading_time: "2026-12-26 02:30:00".into(),
        }],
        meter_notice: Some("照明电表暂不可用".into()),
    };
    let meters_output = RoutedJsonEnvelope::success(
        meters,
        ResolvedRoutedJsonMeta::explicit(CliFeature::Dormitory, ConnectionMode::Direct),
    );
    let meters_value = serde_json::to_value(meters_output).unwrap();
    assert_cli_schema(&meters_value);
    assert_eq!(meters_value["meta"]["feature"], "dormitory");
    assert!(meters_value["data"].get("dormitory").is_none());
    assert_eq!(
        meters_value["data"]["meters"][0]["unitPriceTenThousandths"],
        4883
    );
    assert_eq!(meters_value["data"]["meterNotice"], "照明电表暂不可用");
}
