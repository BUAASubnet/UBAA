use crate::common::assert_cli_schema;
use ubaa_cli::command::{CliFeature, ResolvedRoutedJsonMeta, RoutedJsonEnvelope};
use ubaa_core::facade::{
    ConnectionMode, DormitoryInfo, DormitorySnapshot, ElectricityMeter, FinanceIncome,
    FinanceIncomes, MeterKind,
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
fn 宿舍快照信封符合内置json_schema() {
    let snapshot = DormitorySnapshot {
        dormitory: DormitoryInfo {
            campus: "沙河校区".into(),
            area: "沙河公寓区".into(),
            building: "沙河3号公寓".into(),
            floor: "4".into(),
            room: "401".into(),
            bed: "2".into(),
            bed_code: "SH-3-401-2".into(),
        },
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
    let output = RoutedJsonEnvelope::success(
        snapshot,
        ResolvedRoutedJsonMeta::explicit(CliFeature::Dormitory, ConnectionMode::Direct),
    );
    let value = serde_json::to_value(output).unwrap();
    assert_cli_schema(&value);
    assert_eq!(value["meta"]["feature"], "dormitory");
    assert_eq!(value["data"]["dormitory"]["bedCode"], "SH-3-401-2");
    assert_eq!(value["data"]["meters"][0]["unitPriceTenThousandths"], 4883);
    assert_eq!(value["data"]["meterNotice"], "照明电表暂不可用");
}
