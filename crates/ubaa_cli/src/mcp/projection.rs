use super::McpScope;
use super::queries::{invalid, unavailable};
use rmcp::ErrorData;
use serde_json::{Value, json};
use ubaa_tools::backend::{CampusFacts, RecordingFacts, Timeline};

pub(super) fn output(
    facts: CampusFacts,
    scope: &McpScope,
    keyword: Option<&str>,
    owner: &str,
) -> Result<Value, ErrorData> {
    match facts {
        CampusFacts::MailFolders(folders) if scope.mail => Ok(json!({"folders":folders})),
        CampusFacts::MailList { page, .. } if scope.mail => Ok(json!(page)),
        CampusFacts::MailDetail(mail) if scope.mail => Ok(json!({
            "envelope":mail.envelope, "cc":mail.cc, "reply_to":mail.reply_to,
            "plain_text":mail.plain_text, "attachments":mail.attachments,
            "truncated_due_to_size":mail.truncated_due_to_size, "raw_size_bytes":mail.raw_size_bytes
        })),
        CampusFacts::MailFolders(_)
        | CampusFacts::MailList { .. }
        | CampusFacts::MailDetail(_)
        | CampusFacts::MailReplyTemplate(_) => Err(invalid()),
        CampusFacts::Recording(data) => recording(data, keyword, owner),
        CampusFacts::Spaces(mut spaces) => {
            let campus = scope.campus.as_deref().ok_or_else(invalid)?;
            spaces
                .items
                .retain(|row| row.campus.trim_end_matches("校区") == campus);
            if let Some(rooms) = &mut spaces.rooms {
                rooms.retain(|room| room.campus == campus);
            }
            let rooms = spaces.rooms.map(|rows| {
                rows.into_iter()
                    .map(|row| {
                        json!({"title":row.title, "campus":row.campus,
                       "building":row.building, "sections":row.sections})
                    })
                    .collect::<Vec<_>>()
            });
            let items: Vec<_> = spaces
                .items
                .into_iter()
                .map(|row| {
                    json!({"title":row.title, "campus":row.campus, "building":row.building,
                       "start":row.start, "end":row.end, "status":row.status})
                })
                .collect();
            Ok(json!({"rooms":rooms,"items":items,"missing_sources":spaces.missing_sources}))
        }
        CampusFacts::Loans { items } => {
            let rows: Vec<_> = items.into_iter().map(|loan| {
                json!({"title":loan.title, "loan_date":loan.loan_date, "due_date":loan.due_date,
                       "renew_times":loan.renew_times, "remaining":loan.remaining, "overdue":loan.overdue})
            }).collect();
            Ok(json!({"items":rows}))
        }
        CampusFacts::Academic(mut page) => {
            page.term_summaries = None;
            serde_json::to_value(page).map_err(|_| unavailable())
        }
        CampusFacts::Info(mut page) => {
            if page.exercise_records.is_some() {
                return Err(unavailable());
            }
            page.fitness_metrics = None;
            if let Some(status) = &mut page.app_status {
                status.local_sessions = None;
                status.campus_network = None;
            }
            serde_json::to_value(page).map_err(|_| unavailable())
        }
        CampusFacts::Files(page) => serde_json::to_value(page).map_err(|_| unavailable()),
        CampusFacts::Detail(detail) => serde_json::to_value(detail).map_err(|_| unavailable()),
        CampusFacts::Timeline(_)
        | CampusFacts::Appeals(_)
        | CampusFacts::CampusWebpage(_)
        | CampusFacts::MaterializedFile { .. } => Err(unavailable()),
    }
}

fn recording(data: RecordingFacts, keyword: Option<&str>, owner: &str) -> Result<Value, ErrorData> {
    Ok(match data {
        RecordingFacts::Catalog(catalog) => {
            let sessions: Vec<_> = catalog.sessions.into_iter()
                .filter(|row| {
                    row.status == ubaa_core::facade::ClassroomStatus::Replay
                        && !row.tencent_meeting && !row.sub_id.is_empty()
                })
                .map(|row| {
                    json!({"sub_id":row.sub_id, "title":row.title, "start_secs":row.start_secs})
                })
                .collect();
            json!({"course_id":catalog.course_id,"sessions":sessions})
        }
        RecordingFacts::Summary(_, summary) => {
            json!({"summary":summary.summary,"keywords":summary.keywords})
        }
        RecordingFacts::Overview(..)
        | RecordingFacts::Slides(..)
        | RecordingFacts::ExportedSlides(..)
        | RecordingFacts::ExportedNotes(..) => return Err(unavailable()),
        RecordingFacts::Transcript(_, transcript) => {
            let term = keyword.ok_or_else(invalid)?;
            let hits: Vec<_> = transcript
                .segments
                .into_iter()
                .filter_map(|segment| {
                    let offset = segment.text.find(term)?;
                    if private(&segment.text, owner) {
                        return None;
                    }
                    let start = segment.text[..offset].chars().count().saturating_sub(64);
                    let excerpt: String = segment.text.chars().skip(start).take(192).collect();
                    Some(json!({"begin_ms":segment.begin_ms,"excerpt":excerpt}))
                })
                .take(8)
                .collect();
            json!({"hits":hits})
        }
    })
}

pub(super) fn project(mut value: Value, owner: &str) -> Value {
    fn clean(value: &mut Value, owner: &str) {
        match value {
            Value::Array(items) => items.iter_mut().for_each(|item| clean(item, owner)),
            Value::Object(map) => {
                if map.contains_key("evaluated") || map.contains_key("state") {
                    map.remove("target");
                }
                map.values_mut().for_each(|item| clean(item, owner));
            }
            Value::String(text) => {
                if private(text, owner) {
                    *text = "[已隐藏]".into();
                }
            }
            Value::Bool(_) | Value::Null | Value::Number(_) => {}
        }
    }
    clean(&mut value, owner);
    value
}

fn private(text: &str, owner: &str) -> bool {
    (!owner.is_empty()
        && text
            .to_ascii_lowercase()
            .contains(&owner.to_ascii_lowercase()))
        || ubaa_core::facade::contains_credentials_or_local_path(text)
}

pub(super) fn agenda(
    timeline: Timeline,
    request: &super::queries::AgendaRequest,
    scope: &McpScope,
) -> Value {
    let mut items = Vec::with_capacity(timeline.items.len());
    for row in timeline.items {
        let personal = row.source == "agenda";
        let mut item = json!({"source":row.source, "status":row.status});
        for (key, value) in [("start", row.start), ("end", row.end), ("due", row.due)] {
            if let Some(value) = value {
                item[key] = Value::String(value);
            }
        }
        let show_title = if personal {
            request.include_personal_titles
        } else {
            request.include_titles
        };
        if show_title {
            item["title"] = Value::String(row.title);
        }
        if request.include_locations
            && matches!(row.source.as_str(), "courses" | "exams")
            && let Some(location) = row.location
        {
            item["location"] = Value::String(location);
        }
        if scope.agenda_write {
            if personal {
                item["target"] = json!({"id":row.id, "occurrence_start":row.occurrence_start, "rrule":row.rrule});
            } else if let (Some(source), Some(id)) = (row.school_source, row.school_id.or(row.id)) {
                item["target"] = json!({"id":id, "school_source":source});
            }
        }
        items.push(item);
    }
    json!({"items":items,"missing_sources":timeline.missing_sources,"stale":timeline.stale})
}

#[cfg(test)]
mod tests {
    use super::*;
    use ubaa_core::facade::{Transcript, TranscriptSegment};
    #[test]
    fn 邮件详情只交付纯文本和附件元数据() {
        use ubaa_core::facade::{MailDetail, MailInlineAsset};
        let mail = MailDetail {
            plain_text: "正文".into(),
            html_body: Some("<html>内容</html>".into()),
            inline_assets: vec![MailInlineAsset {
                content_id: "image".into(),
                content_type: "image/png".into(),
                bytes: vec![1, 2],
            }],
            ..Default::default()
        };
        let facts = || CampusFacts::MailDetail(Box::new(mail.clone()));
        assert!(output(facts(), &McpScope::default(), None, "fixture").is_err());
        let scope = McpScope {
            mail: true,
            ..Default::default()
        };
        let value = output(facts(), &scope, None, "fixture").unwrap();
        assert_eq!(value["plain_text"], "正文");
        assert!(value.get("html_body").is_none() && value.get("inline_assets").is_none());
    }

    #[test]
    fn 日程写权限只公开本地覆盖所需的学校键() {
        let request = serde_json::from_value(json!({
            "sources":["assignments"], "start_date":"2026-12-12", "end_date":"2026-12-12"
        }))
        .unwrap();
        let timeline = || Timeline {
            items: vec![ubaa_tools::backend::TimelineRow {
                source: "judge".into(),
                school_source: Some("judge".into()),
                school_id: Some("本地覆盖键".into()),
                course_id: Some("内部课程".into()),
                assignment_id: Some("内部作业".into()),
                title: "未请求的标题".into(),
                status: "pending".into(),
                ..Default::default()
            }],
            ..Default::default()
        };
        let mut scope = McpScope {
            agenda_read: true,
            ..Default::default()
        };
        let mut expected = json!({"source":"judge", "status":"pending"});
        assert_eq!(agenda(timeline(), &request, &scope)["items"][0], expected);
        scope.agenda_write = true;
        expected["target"] = json!({"school_source":"judge", "id":"本地覆盖键"});
        assert_eq!(agenda(timeline(), &request, &scope)["items"][0], expected);
    }

    #[test]
    fn 助手专用数据不进入只读合同() {
        use ubaa_tools::backend::{AppealFacts, CampusInfoPage, CampusInfoRequest};
        assert!(
            serde_json::from_value::<CampusInfoRequest>(json!({"scope":"exercise_records"}))
                .is_err()
        );
        for facts in [
            CampusFacts::Appeals(AppealFacts::Notices(vec![])),
            CampusFacts::Recording(RecordingFacts::Slides(String::new(), 0, vec![])),
            CampusFacts::Recording(RecordingFacts::Overview(
                String::new(),
                Some(ubaa_core::facade::ClassSummary::default()),
                None,
            )),
            CampusFacts::Info(Box::new(CampusInfoPage {
                exercise_records: Some(ubaa_core::facade::YgdkRecordsPage::default()),
                ..Default::default()
            })),
        ] {
            assert!(output(facts, &McpScope::default(), None, "本人").is_err());
        }
    }

    #[test]
    fn 录播目录只返回回放和原有字段() {
        use ubaa_core::facade::{ClassroomCatalog, ClassroomPeriod, ClassroomStatus};
        let sessions = [
            ClassroomStatus::Live,
            ClassroomStatus::Upcoming,
            ClassroomStatus::Replay,
            ClassroomStatus::NoReplay,
        ]
        .into_iter()
        .map(|status| ClassroomPeriod {
            sub_id: "课节".into(),
            title: "示例".into(),
            week: Some(1),
            start_secs: 10,
            end_secs: 20,
            room: "教室".into(),
            lecturer: "教师".into(),
            status,
            tencent_meeting: false,
        })
        .collect();
        let catalog = ClassroomCatalog {
            course_id: "课程".into(),
            title: String::new(),
            teachers: vec![],
            term_name: String::new(),
            sessions,
        };
        assert_eq!(
            recording(RecordingFacts::Catalog(catalog), None, "账号").unwrap(),
            json!({"course_id":"课程","sessions":[{"sub_id":"课节","title":"示例","start_secs":10}]})
        );
    }
    #[test]
    fn 校园信息不暴露身体指标和网络会话() {
        use ubaa_tools::backend::{AppStatus, CampusInfoPage, FitnessMetrics};
        let page = CampusInfoPage {
            app_status: Some(AppStatus {
                online: true,
                campus: "北京".into(),
                route: "direct".into(),
                campus_network: Some("campus".into()),
                local_sessions: Some(vec!["direct".into()]),
            }),
            fitness_metrics: Some(FitnessMetrics {
                lung_ml: Some(4000.0),
                ..Default::default()
            }),
            ..Default::default()
        };
        assert_eq!(
            output(
                CampusFacts::Info(Box::new(page)),
                &McpScope::default(),
                None,
                "账号"
            )
            .unwrap(),
            json!({"app_status":{"online":true,"campus":"北京","route":"direct"},"partial":false,"stale":false})
        );
    }

    #[test]
    fn mcp财务分别返回收入与报销明细和汇总() {
        use ubaa_core::facade::{
            FinanceIncome, FinancePrivateReimbursement, FinanceReimbursementStatus,
        };
        use ubaa_tools::backend::{CampusInfoPage, CampusInfoRequest, CampusInfoScope};

        for (scope, field, total, expected) in [
            ("finance", "paid_yuan", "paid_total_yuan", "100.00"),
            (
                "reimbursements",
                "amount_yuan",
                "succeeded_total_yuan",
                "356.80",
            ),
        ] {
            let request: CampusInfoRequest =
                serde_json::from_value(json!({"scope":scope})).unwrap();
            let mut page = CampusInfoPage::default();
            match request.scope {
                CampusInfoScope::Finance => {
                    page.finance = Some(vec![
                        FinanceIncome {
                            id: "internal-income".into(),
                            project: Some("助研".into()),
                            project_code: None,
                            project_name: None,
                            year: None,
                            month: None,
                            recorded_date: None,
                            department: None,
                            description: None,
                            paid_cents: Some(10000),
                            tax_cents: None,
                            amount_cents: None,
                            tax_rate: None,
                        }
                        .into(),
                    ]);
                }
                CampusInfoScope::Reimbursements => {
                    page.reimbursements = Some(vec![
                        FinancePrivateReimbursement {
                            id: "internal-reimbursement".into(),
                            voucher_date: None,
                            voucher_number: Some("V01".into()),
                            entry_number: "2".into(),
                            summary: Some("差旅".into()),
                            balance_cents: Some(35680),
                            counterparty: None,
                            counterparty_bank: None,
                            status: FinanceReimbursementStatus::Success,
                            status_text: None,
                        }
                        .into(),
                    ]);
                }
                _ => panic!(),
            }
            page.select_finance(None);
            let grant = McpScope {
                campus_info: true,
                ..Default::default()
            };
            let value = project(
                output(CampusFacts::Info(Box::new(page)), &grant, None, "账号").unwrap(),
                "账号",
            );
            assert_eq!(value[scope][0][field], expected);
            assert_eq!(value[format!("{scope}_summary")][total], expected);
            assert!(value[scope][0].get("id").is_none());
            assert!(!value.to_string().contains("internal"));
            assert!(!value.to_string().contains("balance"));
        }
    }

    #[test]
    fn mcp宿舍位置与电表分离投影且省略内部标识() {
        use ubaa_tools::backend::{
            CampusInfoPage, DormitoryFact, ElectricityFact, ElectricityMeterFact,
        };
        let dorm_page = CampusInfoPage {
            dormitory: Some(DormitoryFact {
                campus: "杭州".into(),
                area: "沙河".into(),
                building: "A".into(),
                floor: "3".into(),
                room: "301".into(),
                bed: "1".into(),
            }),
            ..Default::default()
        };
        let dorm = output(
            CampusFacts::Info(Box::new(dorm_page)),
            &McpScope::default(),
            None,
            "账号",
        )
        .unwrap();
        assert_eq!(dorm["dormitory"]["room"], "301");
        assert!(dorm["dormitory"].get("bed_code").is_none());
        assert!(dorm["dormitory"].get("meters").is_none());
        assert!(dorm.get("electricity").is_none());

        let meter_page = CampusInfoPage {
            electricity: Some(ElectricityFact {
                meters: vec![ElectricityMeterFact {
                    kind: ubaa_core::facade::MeterKind::Lighting,
                    remaining_kwh: 1.0,
                    unit_price_yuan: "0.48".into(),
                    estimated_fee_yuan: "42.24".into(),
                    reading_time: "2026-12-26T10:00:00".into(),
                }],
                meter_notice: None,
            }),
            ..Default::default()
        };
        let electricity = output(
            CampusFacts::Info(Box::new(meter_page)),
            &McpScope::default(),
            None,
            "账号",
        )
        .unwrap();
        assert!(
            electricity["electricity"]["meters"][0]
                .get("meter_no")
                .is_none()
        );
        assert!(electricity["electricity"]["meters"][0].get("id").is_none());
        assert_eq!(
            electricity["electricity"]["meters"][0]["estimated_fee_yuan"],
            "42.24"
        );
        assert!(electricity.get("dormitory").is_none());
    }
    #[test]
    fn 学期摘要不改变原有成绩输出() {
        use ubaa_tools::backend::{AcademicPage, GradeTotals};
        let page = AcademicPage {
            statistics: Some(GradeTotals {
                course_count: 2,
                ..Default::default()
            }),
            term_summaries: Some(vec![GradeTotals::default()]),
            ..Default::default()
        };
        let value = output(
            CampusFacts::Academic(Box::new(page)),
            &McpScope::default(),
            None,
            "",
        )
        .unwrap();
        assert_eq!(
            value,
            json!({"statistics":{"course_count":2},"partial":false,"stale":false})
        );
    }

    #[test]
    fn 只交付单课节有界片段且截断前排除敏感正文() {
        let segments = (0..12)
            .map(|index| TranscriptSegment {
                begin_ms: index,
                end_ms: index + 1,
                text: format!(
                    "{}{}查询条件{}",
                    if index == 0 { "提取码：" } else { "" },
                    "前".repeat(80),
                    "后".repeat(160)
                ),
            })
            .collect();
        let value = recording(
            RecordingFacts::Transcript("资源标识".into(), Transcript { segments }),
            Some("查询条件"),
            "合成账号",
        )
        .unwrap();
        assert!(!value.to_string().contains("资源标识"));
        let hits = value["hits"].as_array().unwrap();
        assert_eq!(hits.len(), 8);
        assert_eq!(hits[0]["begin_ms"], 1);
        assert_eq!(hits[0]["excerpt"].as_str().unwrap().chars().count(), 192);
    }

    #[test]
    fn 仅隐藏凭据和本地路径() {
        for text in [
            "《密码学》",
            "OAuth Token",
            "task-123",
            "https://course.buaa.edu.cn/page",
            "https://github.com/users/foo",
            "课程讲义",
        ] {
            assert!(!private(text, ""), "{text}");
            assert!(!private(text, "合成账号"), "{text}");
        }
        for text in [
            "password=fixture",
            "user_password=fixture",
            "refresh_token=eyJabc",
            "client_secret=fixture",
            "x_api_key=fixture",
            "JSESSIONID=abc123",
            "PHPSESSID=abc123",
            r#"{"password": "123"}"#,
            r#"{"token": "abc"}"#,
            r#"{"密码": "1234"}"#,
            "Token：abc",
            "提取码=8a9b",
            "密码=1234",
            "token: abc",
            "Authorization: abc",
            "Cookie: abc",
            "Bearer abc",
            "sk-1234567890abcdef",
            "密码：示例",
            "学号: 1234",
            concat!("/", "Users/demo/data"),
            concat!("file:///", "Users/demo/a.pdf"),
            concat!("file:///C:/", "Users/demo/a.pdf"),
            concat!("保存在/", "Users/demo/成绩单.pdf"),
            "位于~/Documents/a.txt",
            "[/tmp/a.txt]",
            "~/data",
            r"C:\data",
            "/tmp/data",
        ] {
            assert!(private(text, "合成账号"), "{text}");
        }
    }

    #[test]
    fn 外部资料隐藏账号凭据路径和提取码() {
        let data = json!({"items":["合成账号", "提取码：示例", "Cookie: 示例", "/tmp/fixture.txt", "课程讲义"]});
        assert_eq!(
            project(data, "合成账号")["items"],
            json!(["[已隐藏]", "[已隐藏]", "[已隐藏]", "[已隐藏]", "课程讲义"])
        );
    }
}
