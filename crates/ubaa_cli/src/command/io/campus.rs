//! 校园查询的人类可读输出；仅消费 Core 的公开投影。
use super::schema::CliFeature;
use serde_json::Value;
use std::io::{self, Write};
use ubaa_core::facade::ConnectionMode;

pub(super) fn write<W: Write>(
    stdout: &mut W,
    feature: CliFeature,
    route: ConnectionMode,
    data: &Value,
) -> io::Result<bool> {
    if feature == CliFeature::Dormitory {
        return write_dormitory(stdout, data);
    }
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

fn write_dormitory<W: Write>(stdout: &mut W, data: &Value) -> io::Result<bool> {
    let dorm = &data["dormitory"];
    for (key, label) in [
        ("campus", "校区"),
        ("area", "区域"),
        ("building", "楼宇"),
        ("floor", "楼层"),
        ("room", "房间"),
        ("bed", "床位"),
        ("bedCode", "床位编码"),
    ] {
        writeln!(
            stdout,
            "{label}：{}",
            dorm[key].as_str().unwrap_or_default()
        )?;
    }
    if let Some(notice) = data["meterNotice"].as_str().filter(|s| !s.is_empty()) {
        writeln!(stdout, "电表提示：{notice}")?;
    }
    match data["meters"].as_array() {
        Some(meters) if !meters.is_empty() => {
            for meter in meters {
                let kind = match meter["kind"].as_str() {
                    Some("air_conditioning") => "空调电表",
                    Some("lighting") => "照明电表",
                    _ => "电表",
                };
                writeln!(
                    stdout,
                    "{kind}：剩余 {} 度，预估电费 {} 元，单价 {} 元/度",
                    meter["remainingKwh"],
                    fixed_i64(
                        meter["referenceAmountCents"].as_i64().unwrap_or_default(),
                        2
                    ),
                    fixed_u32(
                        meter["unitPriceTenThousandths"]
                            .as_u64()
                            .unwrap_or_default(),
                        4
                    )
                )?;
                writeln!(
                    stdout,
                    "表号：{}，ID：{}，读数时间：{}",
                    meter["meterNo"].as_str().unwrap_or_default(),
                    meter["id"],
                    meter["readingTime"].as_str().unwrap_or_default()
                )?;
            }
        }
        _ => writeln!(stdout, "电表：暂无可用数据")?,
    }
    Ok(true)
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
    fn 宿舍输出格式化定点金额并保留故障提示() {
        let data = serde_json::json!({
            "dormitory":{"campus":"杭州","area":"沙河","building":"A","floor":"3","room":"301","bed":"1","bedCode":"A-301-1"},
            "meters":[{"kind":"lighting","remainingKwh":12.5,"unitPriceTenThousandths":4883,"referenceAmountCents":-5,"meterNo":"M","id":7,"readingTime":"2026-12-26T10:00:00"}],
            "meterNotice":"空调电表暂不可用"
        });
        let mut output = Vec::new();
        assert!(
            write(
                &mut output,
                CliFeature::Dormitory,
                ConnectionMode::Direct,
                &data
            )
            .unwrap()
        );
        let output = String::from_utf8(output).unwrap();
        assert!(!output.contains("查询路线"), "{output}");
        assert!(output.contains("单价 0.4883 元/度"), "{output}");
        assert!(output.contains("预估电费 -0.05 元"), "{output}");
        assert!(output.contains("电表提示：空调电表暂不可用"), "{output}");
    }
}
