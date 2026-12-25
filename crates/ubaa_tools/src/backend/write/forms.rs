use super::{CampusOutcome, CampusWrite, PreparedWrite, ReadError, ReadResult};
use crate::backend::CampusClient;
use base64::{Engine as _, engine::general_purpose::STANDARD};
use chrono::{Duration, NaiveDateTime, Timelike};
use std::sync::Arc;
use ubaa_core::facade::{ActionEligibility, YgdkItem, YgdkPhotoUpload};
use ubaa_core::facade::{ConnectionMode, UbaaClient, YgdkClockinSubmitRequest};

pub struct ExerciseInput {
    pub request: YgdkClockinSubmitRequest,
    pub route: ConnectionMode,
}
#[derive(Clone, Default, serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ExerciseAutoInput {
    pub item_query: Option<String>,
    pub place: Option<String>,
    pub start_time: Option<String>,
    pub end_time: Option<String>,
    pub share_to_square: Option<bool>,
    #[serde(skip)]
    pub photo: Option<YgdkPhotoUpload>,
}

impl ExerciseAutoInput {
    fn request(
        self,
        items: &[YgdkItem],
        now: NaiveDateTime,
    ) -> ReadResult<YgdkClockinSubmitRequest> {
        let mut valid = items.iter().filter(|item| {
            item.submit_eligibility == ActionEligibility::Allowed && item.submit_target.is_some()
        });
        let item = if let Some(query) = self.item_query.as_deref().map(str::trim) {
            valid
                .clone()
                .find(|item| item.name == query)
                .or_else(|| valid.find(|item| !query.is_empty() && item.name.contains(query)))
        } else {
            valid
                .clone()
                .find(|item| item.name.contains('跑'))
                .or_else(|| valid.min_by_key(|item| item.sort.unwrap_or(i32::MAX)))
        };
        let target = item.and_then(|item| item.submit_target).ok_or_else(|| {
            ReadError::Business("没有匹配的可打卡项目，请更换项目或使用手动表单".into())
        })?;
        let (start_time, end_time) = match (self.start_time, self.end_time) {
            (Some(start), Some(end)) => (start.trim().into(), end.trim().into()),
            (None, None) => {
                let (date, hour) = if now.hour() < 9 {
                    (now.date() - Duration::days(1), 20)
                } else {
                    (now.date(), (now.hour() - 1).clamp(8, 21))
                };
                (
                    format!("{date} {hour:02}:00"),
                    format!("{date} {:02}:00", hour + 1),
                )
            }
            _ => return Err(ReadError::Business("开始时间和结束时间需要同时填写".into())),
        };
        let place = self
            .place
            .as_deref()
            .map(str::trim)
            .filter(|place| !place.is_empty())
            .unwrap_or("操场");
        let photo = if let Some(photo) = self.photo {
            photo
        } else {
            let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+lmCcAAAAASUVORK5CYII=";
            YgdkPhotoUpload {
                bytes: STANDARD.decode(png).map_err(|_| ReadError::Unavailable)?,
                file_name: "ygdk_auto.png".into(),
                mime_type: "image/png".into(),
            }
        };
        Ok(YgdkClockinSubmitRequest {
            target,
            start_time,
            end_time,
            place: Some(place.into()),
            share_to_square: self.share_to_square.unwrap_or(false),
            photo,
        })
    }
}
pub struct ScanInput {
    pub qr: String,
    pub course_id: String,
    pub route: ConnectionMode,
}
impl CampusClient {
    pub(super) async fn prepare_auto_exercise(
        &self,
        input: ExerciseAutoInput,
    ) -> ReadResult<PreparedWrite> {
        if !self.online {
            return Err(ReadError::Unavailable);
        }
        let overview = self.client.ygdk_overview().await?;
        let now = chrono::Utc::now()
            .with_timezone(&chrono_tz::Asia::Shanghai)
            .naive_local();
        let request = input.request(&overview.data.items, now)?;
        self.prepare_exercise(Arc::new(ExerciseInput {
            request,
            route: overview.resolution.mode,
        }))
        .await
    }
    pub(super) async fn prepare_exercise(
        &self,
        input: Arc<ExerciseInput>,
    ) -> ReadResult<PreparedWrite> {
        if !self.online {
            return Err(ReadError::Unavailable);
        }
        let check = self.client.preflight_ygdk_submit(&input.request).await?;
        if check.resolution.mode != input.route || check.data.request != input.request {
            return Err(ReadError::Stale);
        }
        Ok(exercise_card(input, &check.data.item_name))
    }
}
fn exercise_card(input: Arc<ExerciseInput>, name: &str) -> PreparedWrite {
    PreparedWrite {
        action_label: "提交阳光打卡".into(),
        target: format!(
            "{} · {}",
            name,
            crate::snapshot::display_span(
                &input.request.start_time,
                Some(&input.request.end_time),
                false
            )
        ),
        consequence: format!(
            "地点：{}，提交{}和锻炼记录，{}",
            input.request.place.as_deref().unwrap_or("未填写"),
            if input.request.photo.file_name == "ygdk_auto.png" {
                "默认自动填充图"
            } else {
                "所选照片"
            },
            if input.request.share_to_square {
                "公开分享到广场"
            } else {
                "不分享到广场"
            }
        ),
        command: CampusWrite::Exercise(input),
        baseline: None,
        conflicts: vec![],
    }
}
impl CampusClient {
    pub(super) async fn commit_exercise(&self, input: &ExerciseInput) -> CampusOutcome {
        let result = match self
            .client
            .ygdk_submit_if_route_matches(input.request.clone(), input.route)
            .await
        {
            Ok(result) => result.data,
            Err(error) => return super::write_error_outcome(&error.error),
        };
        if !result.success {
            return CampusOutcome::Rejected(None);
        }
        let Some(record) = result.record_id else {
            return CampusOutcome::Uncertain;
        };
        let target = &input.request.target;
        if self
            .client
            .ygdk_records(1, 20, Some(target.classify_id))
            .await
            .is_ok_and(|rows| {
                rows.resolution.mode == input.route
                    && rows
                        .data
                        .content
                        .iter()
                        .any(|row| row.record_id == record && row.item_id == Some(target.item_id))
            })
        {
            CampusOutcome::applied(record.to_string(), None)
        } else {
            CampusOutcome::Uncertain
        }
    }
    pub(super) async fn prepare_scan(&self, input: Arc<ScanInput>) -> ReadResult<PreparedWrite> {
        if !self.online || UbaaClient::parse_signin_scan_qr(&input.qr)?.course_id != input.course_id
        {
            return Err(ReadError::Stale);
        }
        let today = self.client.signin_today().await?;
        let mut matches = today
            .data
            .iter()
            .filter(|row| row.signin_target.as_deref() == Some(input.course_id.as_str()));
        let row = matches.next().ok_or(ReadError::Stale)?;
        if today.resolution.mode != input.route
            || matches.next().is_some()
            || row.sign_status == Some(1)
        {
            return Err(ReadError::Stale);
        }
        Ok(PreparedWrite {
            action_label: "课堂签到".into(),
            target: format!(
                "{} · {}",
                row.course_name,
                crate::snapshot::display_span(
                    &row.class_begin_time,
                    Some(&row.class_end_time),
                    false
                )
            ),
            consequence: "提交课堂签到".into(),
            command: CampusWrite::Scan(input),
            baseline: None,
            conflicts: vec![],
        })
    }
    pub(super) async fn commit_scan(&self, input: &ScanInput) -> CampusOutcome {
        let Ok(check) = self.client.prepare_signin_scan().await else {
            return CampusOutcome::Rejected(None);
        };
        if check.resolution.mode != input.route {
            return CampusOutcome::Rejected(None);
        }
        match self.client.commit_signin_scan(check.data, &input.qr).await {
            Err(error) => return super::write_error_outcome(&error.error),
            Ok(result) if !result.data.success => return CampusOutcome::Rejected(None),
            Ok(_) => (),
        }
        if self.client.signin_today().await.is_ok_and(|after| {
            after.resolution.mode == input.route
                && after
                    .data
                    .iter()
                    .any(|row| row.course_id == input.course_id && row.sign_status == Some(1))
        }) {
            CampusOutcome::applied(input.course_id.clone(), None)
        } else {
            CampusOutcome::Uncertain
        }
    }
}

#[test]
fn 自动打卡按北京时间选择有效项目并展示公开范围() {
    use ubaa_core::facade::YgdkSubmitTarget;
    let item = |name: &str, item_id| YgdkItem {
        name: name.into(),
        item_id,
        sort: Some(item_id),
        submit_target: Some(YgdkSubmitTarget {
            classify_id: 1,
            item_id,
        }),
        submit_eligibility: ActionEligibility::Allowed,
        ..Default::default()
    };
    let mut items = [
        item("慢跑", 4),
        item("游泳", 2),
        item("跑步", 3),
        item("散步", 1),
    ];
    items[0].submit_eligibility = ActionEligibility::Denied;
    let morning = "2026-01-01T08:59:00".parse().unwrap();
    let request = ExerciseAutoInput::default()
        .request(&items, morning)
        .unwrap();
    assert_eq!(request.target.item_id, 3);
    assert_eq!(request.start_time, "2025-12-31 20:00");
    assert_eq!(request.end_time, "2025-12-31 21:00");
    assert_eq!(request.place.as_deref(), Some("操场"));
    assert!(request.photo.bytes.starts_with(b"\x89PNG"));
    let card = |request| {
        exercise_card(
            Arc::new(ExerciseInput {
                request,
                route: ConnectionMode::Direct,
            }),
            "跑步",
        )
    };
    let preview = card(request);
    assert!(preview.target.contains("跑步") && preview.target.contains("20:00–21:00"));
    for label in ["操场", "不分享到广场", "默认自动填充图"] {
        assert!(preview.consequence.contains(label));
    }
    items[2].submit_target = None;
    let options = ExerciseAutoInput {
        share_to_square: Some(true),
        ..Default::default()
    };
    let request = options
        .request(&items, "2026-01-01T09:00:00".parse().unwrap())
        .unwrap();
    assert_eq!(request.target.item_id, 1);
    assert_eq!(request.start_time, "2026-01-01 08:00");
    assert_eq!(request.end_time, "2026-01-01 09:00");
    assert!(card(request).consequence.contains("公开分享到广场"));
}
