//! 阳光打卡 handler。

use crate::command::args::{YgdkArgs, YgdkCommand};
use crate::command::execute::routed_readonly;
use crate::command::io::input::{internal_error, invalid_input};
use crate::command::io::schema::CommandOutput;
use crate::command::io::schema::{CliFeature, RecordSummary};
use ubaa_core::facade::UbaaClient;
use ubaa_core::facade::{Routed, RoutedError, RoutedResult, YgdkRecord, YgdkRecordsPage};

pub(in crate::command::execute) async fn run_routed_ygdk(
    arguments: YgdkArgs,
    client: &UbaaClient,
    prepared: Option<ubaa_core::facade::YgdkClockinSubmitRequest>,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        YgdkCommand::Overview => routed_readonly(client.ygdk_overview().await, CliFeature::Ygdk),
        YgdkCommand::Records { page, size } => routed_readonly(
            client
                .ygdk_records(page, size, None)
                .await
                .map(|Routed { data, resolution }| Routed {
                    data: safe_records(data),
                    resolution,
                }),
            CliFeature::Ygdk,
        ),
        YgdkCommand::Submit { confirm_write, .. } => {
            let result = if confirm_write {
                let request = prepared.ok_or_else(|| RoutedError {
                    error: internal_error("缺少打卡照片快照"),
                    resolution: None,
                })?;
                client.ygdk_submit(request).await
            } else {
                Err(RoutedError {
                    error: invalid_input("打卡是写操作，必须显式指定 --confirm-write"),
                    resolution: None,
                })
            };
            routed_readonly(result, CliFeature::Ygdk)
        }
    }
}

fn safe_records(page: YgdkRecordsPage) -> YgdkRecordsPage<RecordSummary> {
    YgdkRecordsPage {
        content: page.content.into_iter().map(safe_record).collect(),
        total: page.total,
        page: page.page,
        size: page.size,
        has_more: page.has_more,
    }
}

fn safe_record(record: YgdkRecord) -> RecordSummary {
    RecordSummary {
        record_id: record.record_id,
        item_id: record.item_id,
        item_name: record.item_name,
        start_time: record.start_time,
        end_time: record.end_time,
        place: record.place,
        image_count: i32::try_from(record.images.len()).unwrap_or(i32::MAX),
        is_open: record.is_open,
        state: record.state,
        created_at: record.created_at,
        created_at_label: record.created_at_label,
    }
}

#[test]
fn 阳光打卡记录仅公开图片数量且不泄露图片地址() {
    const RECORD_IMAGE_SENTINEL: &str = "https://ygdk.invalid/private.jpg?token=SENTINEL";
    let page = safe_records(YgdkRecordsPage {
        content: vec![YgdkRecord {
            record_id: 77,
            item_id: Some(22),
            item_name: Some("脱敏项目".into()),
            start_time: Some("2026-04-01 08:00".into()),
            end_time: Some("2026-04-01 09:00".into()),
            place: Some("脱敏地点".into()),
            images: vec![
                RECORD_IMAGE_SENTINEL.into(),
                "https://ygdk.invalid/second.jpg".into(),
            ],
            is_open: true,
            state: Some(1),
            created_at: Some("2026-04-01 09:01".into()),
            created_at_label: Some("刚刚".into()),
        }],
        total: 1,
        page: 1,
        size: 20,
        has_more: false,
    });
    let value = serde_json::to_value(page).unwrap();
    assert_eq!(value["content"][0]["imageCount"], 2);
    assert!(value["content"][0].get("images").is_none());
    assert!(!value.to_string().contains("SENTINEL"));
}
