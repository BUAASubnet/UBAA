use super::queries::{invalid, unavailable};
use rmcp::ErrorData;
use serde_json::{Value, json};
use ubaa_runtime::McpScope;
use ubaa_tools::backend::{CampusFacts, RecordingFacts};

pub(super) fn output(
    facts: CampusFacts,
    scope: &McpScope,
    keyword: Option<&str>,
    owner: &str,
) -> Result<Value, ErrorData> {
    match facts {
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
        CampusFacts::Files(_) | CampusFacts::Info(_) | CampusFacts::Detail(_) => {
            serde_json::to_value(facts).map_err(|_| unavailable())
        }
        CampusFacts::Timeline(_) => Err(unavailable()),
    }
}

fn recording(data: RecordingFacts, keyword: Option<&str>, owner: &str) -> Result<Value, ErrorData> {
    Ok(match data {
        RecordingFacts::Catalog(catalog) => {
            let sessions: Vec<_> = catalog.sessions.into_iter().map(|row| {
                json!({"sub_id":row.sub_id, "title":row.title, "start_secs":row.start_secs})
            }).collect();
            json!({"course_id":catalog.course_id,"sessions":sessions})
        }
        RecordingFacts::Summary(_, summary) => {
            json!({"summary":summary.summary,"keywords":summary.keywords})
        }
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
    let lower = text.to_ascii_lowercase();
    lower.contains(&owner.to_ascii_lowercase())
        || [
            "密码",
            "验证码",
            "学号",
            "student_id",
            "studentid",
            "schoolid",
            "school_id",
            "学生证号",
            "提取码",
            "门锁码",
            "密钥",
            "cookie",
            "token",
            "authorization",
            "bearer ",
            "password",
            "api_key",
            "api-key",
            "api key",
            "secret",
            "pwd=",
            "sessionid",
            "accesskey",
            "cgyy_lock_code",
            "sk-",
            "://",
            "/users/",
            "/home/",
            "/private/",
            "/tmp/",
            "/var/",
            "/volumes/",
            "/etc/",
            "/opt/",
            "/root/",
            "/mnt/",
            ":/",
            "~/",
            ":\\",
        ]
        .iter()
        .any(|part| lower.contains(part))
}

#[cfg(test)]
mod tests {
    use super::*;
    use ubaa_core::facade::{Transcript, TranscriptSegment};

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
    fn 外部资料隐藏账号凭据路径和提取码() {
        let data = json!({"items":["合成账号", "提取码：示例", "Cookie: 示例", "/tmp/fixture.txt", "课程讲义"]});
        assert_eq!(
            project(data, "合成账号")["items"],
            json!(["[已隐藏]", "[已隐藏]", "[已隐藏]", "[已隐藏]", "课程讲义"])
        );
    }
}
