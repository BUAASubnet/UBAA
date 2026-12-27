//! 校园查询的人类可读输出；仅消费 Core 的公开投影。
use super::schema::CliFeature;
use serde_json::Value;
use std::io::{self, Write};
use ubaa_core::facade::{ConnectionMode, DormitoryInfo, ElectricityMeters, MeterKind};

pub(super) fn write<W: Write>(
    stdout: &mut W,
    feature: CliFeature,
    route: ConnectionMode,
    data: &Value,
) -> io::Result<bool> {
    if !matches!(feature, CliFeature::Portal | CliFeature::Network) {
        return Ok(false);
    }
    writeln!(stdout, "查询路线：{route:?}")?;
    if feature == CliFeature::Network {
        let free_label = if data["remainingExcludesPackages"] == false {
            "免费流量剩余（含套餐）"
        } else {
            "免费流量剩余（不含套餐）"
        };
        if let Some(products) = data["products"].as_array() {
            for product in products {
                writeln!(
                    stdout,
                    "网络产品：{}",
                    product["productName"].as_str().unwrap_or_default()
                )?;
                for (key, label) in [
                    ("used", "已用流量"),
                    ("freeRemaining", free_label),
                    ("billableRemaining", "计费流量剩余（不含套餐）"),
                ] {
                    // 杭州认证网关只提供已用流量，缺失的剩余项不输出。
                    if !product[key].is_null() {
                        writeln!(stdout, "{label}：{}", amount(&product[key]))?;
                    }
                }
            }
        }
        writeln!(stdout, "取得时间：{}", data["fetchedAt"])?;
    } else if let Some(identity) = data["identity"].as_str() {
        writeln!(stdout, "身份：{identity}")?;
        writeln!(
            stdout,
            "学院：{}",
            data["department"].as_str().unwrap_or_default()
        )?;
        writeln!(stdout, "取得时间：{}", data["fetchedAt"])?;
    } else {
        for (key, label) in [
            ("networkBalance", "网费余额"),
            ("cardBalance", "校园卡余额"),
            ("unreadMail", "未读邮件"),
            ("borrowedBooks", "待还图书"),
            ("cloudStorageRemaining", "云盘剩余空间"),
        ] {
            let item = &data[key];
            let display = if item["status"] == "success" {
                if item["value"].is_object() {
                    amount(&item["value"])
                } else {
                    item["value"].to_string()
                }
            } else {
                "暂不可用".into()
            };
            writeln!(
                stdout,
                "{label}：{display}（取得时间：{}）",
                item["fetchedAt"]
            )?;
        }
    }
    Ok(true)
}

pub(super) fn write_dormitory_info<W: Write>(
    stdout: &mut W,
    dorm: &DormitoryInfo,
) -> io::Result<()> {
    for (label, value) in [
        ("校区", dorm.campus.as_str()),
        ("区域", dorm.area.as_str()),
        ("楼宇", dorm.building.as_str()),
        ("楼层", dorm.floor.as_str()),
        ("房间", dorm.room.as_str()),
        ("床位", dorm.bed.as_str()),
        ("床位编码", dorm.bed_code.as_str()),
    ] {
        writeln!(stdout, "{label}：{value}")?;
    }
    Ok(())
}

pub(super) fn write_dormitory_meters<W: Write>(
    stdout: &mut W,
    data: &ElectricityMeters,
) -> io::Result<()> {
    if let Some(notice) = data.meter_notice.as_deref().filter(|s| !s.is_empty()) {
        writeln!(stdout, "电表提示：{notice}")?;
    }
    if data.meters.is_empty() {
        writeln!(stdout, "电表：暂无可用数据")?;
        return Ok(());
    }
    for meter in &data.meters {
        let kind = match meter.kind {
            MeterKind::AirConditioning => "空调电表",
            MeterKind::Lighting => "照明电表",
        };
        writeln!(
            stdout,
            "{kind}：剩余 {} 度，预估电费 {} 元，单价 {} 元/度",
            meter.remaining_kwh,
            fixed_i64(meter.reference_amount_cents, 2),
            fixed_u32(u64::from(meter.unit_price_ten_thousandths), 4)
        )?;
        writeln!(
            stdout,
            "表号：{}，ID：{}，读数时间：{}",
            meter.meter_no, meter.id, meter.reading_time
        )?;
    }
    Ok(())
}

fn amount(value: &Value) -> String {
    format!(
        "{}{}",
        value["value"].as_str().unwrap_or_default(),
        value["unit"].as_str().unwrap_or_default()
    )
}

fn fixed_u32(value: u64, scale: usize) -> String {
    let base = 10_u64.pow(u32::try_from(scale).expect("decimal scale fits u32"));
    let whole = value / base;
    let fraction = format!("{:0width$}", value % base, width = scale);
    let fraction = fraction.trim_end_matches('0');
    if fraction.len() < 2 {
        format!("{whole}.{fraction:0<2}")
    } else {
        format!("{whole}.{fraction}")
    }
}

fn fixed_i64(value: i64, scale: usize) -> String {
    let sign = if value < 0 { "-" } else { "" };
    format!("{sign}{}", fixed_u32(value.unsigned_abs(), scale))
}

#[cfg(test)]
mod tests {
    use super::*;
    use ubaa_core::facade::{
        CampusAmount, CampusMetric, CampusMetrics, NetworkProductUsage, NetworkUsage, PortalProfile,
    };

    fn campus_profile() -> PortalProfile {
        PortalProfile {
            identity: "本科生".into(),
            department: "示例学院".into(),
            fetched_at: 123,
        }
    }

    fn campus_metrics() -> CampusMetrics {
        CampusMetrics {
            network_balance: CampusMetric::Success {
                value: amount("12.34", ""),
                fetched_at: 123,
            },
            card_balance: CampusMetric::Success {
                value: amount("20.50", "元"),
                fetched_at: 124,
            },
            unread_mail: CampusMetric::Failure {
                error: ubaa_core::facade::UbaaError::upstream_unavailable("该校园指标暂时不可用"),
                fetched_at: 125,
            },
            borrowed_books: CampusMetric::Success {
                value: 0,
                fetched_at: 126,
            },
            cloud_storage_remaining: CampusMetric::Success {
                value: amount("80.125", "G"),
                fetched_at: 127,
            },
        }
    }

    fn amount(value: &str, unit: &str) -> CampusAmount {
        CampusAmount {
            value: value.into(),
            unit: unit.into(),
        }
    }

    fn campus_network() -> NetworkUsage {
        NetworkUsage {
            products: vec![NetworkProductUsage {
                product_name: "合成学生产品".into(),
                used: amount("90.001", "G"),
                free_remaining: Some(amount("0", "byte")),
                billable_remaining: Some(amount("40.125", "G")),
            }],
            remaining_excludes_packages: false,
            fetched_at: 128,
        }
    }

    #[test]
    fn 校园人类输出保留中文含义和单项错误() {
        for (group, operation, labels) in [
            ("portal", "profile", vec!["身份：本科生", "学院：示例学院"]),
            (
                "portal",
                "metrics",
                vec!["云盘剩余空间：80.125G", "未读邮件：暂不可用", "待还图书：0"],
            ),
            (
                "network",
                "usage",
                vec![
                    "已用流量：90.001G",
                    "免费流量剩余（含套餐）：0byte",
                    "计费流量剩余（不含套餐）：40.125G",
                ],
            ),
        ] {
            let (feature, data) = match (group, operation) {
                ("portal", "profile") => (
                    CliFeature::Portal,
                    serde_json::to_value(campus_profile()).unwrap(),
                ),
                ("portal", "metrics") => (
                    CliFeature::Portal,
                    serde_json::to_value(campus_metrics()).unwrap(),
                ),
                _ => (
                    CliFeature::Network,
                    serde_json::to_value(campus_network()).unwrap(),
                ),
            };
            let mut output = Vec::new();
            assert!(write(&mut output, feature, ConnectionMode::Direct, &data).unwrap());
            let output = String::from_utf8(output).unwrap();
            for label in labels {
                assert!(output.contains(label), "缺少语义结果：{label}");
            }
        }
    }

    #[test]
    fn 宿舍位置与电表输出独立渲染且不显示路线() {
        let info = DormitoryInfo {
            campus: "杭州".into(),
            area: "沙河".into(),
            building: "A".into(),
            floor: "3".into(),
            room: "301".into(),
            bed: "1".into(),
            bed_code: "A-301-1".into(),
        };
        let mut info_out = Vec::new();
        write_dormitory_info(&mut info_out, &info).unwrap();
        let info_out = String::from_utf8(info_out).unwrap();
        assert!(!info_out.contains("查询路线"), "{info_out}");
        assert!(info_out.contains("房间：301"), "{info_out}");
        assert!(info_out.contains("床位编码：A-301-1"), "{info_out}");
        assert!(!info_out.contains("电表"), "{info_out}");

        let meters = ElectricityMeters {
            meters: vec![ubaa_core::facade::ElectricityMeter {
                kind: MeterKind::Lighting,
                id: 7,
                meter_no: "M".into(),
                address: "A301[照明]".into(),
                remaining_kwh: 12.5,
                unit_price_ten_thousandths: 4883,
                reference_amount_cents: -5,
                reading_time: "2026-12-26T10:00:00".into(),
            }],
            meter_notice: Some("空调电表暂不可用".into()),
        };
        let mut meters_out = Vec::new();
        write_dormitory_meters(&mut meters_out, &meters).unwrap();
        let meters_out = String::from_utf8(meters_out).unwrap();
        assert!(!meters_out.contains("查询路线"), "{meters_out}");
        assert!(!meters_out.contains("床位编码"), "{meters_out}");
        assert!(meters_out.contains("单价 0.4883 元/度"), "{meters_out}");
        assert!(meters_out.contains("预估电费 -0.05 元"), "{meters_out}");
        assert!(
            meters_out.contains("电表提示：空调电表暂不可用"),
            "{meters_out}"
        );
    }
}
