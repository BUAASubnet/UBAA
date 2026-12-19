use crate::agent::protocol::{CoverageState, ToolProjection, UiCard};
use crate::{HistoryCardKind as Kind, HistoryCardView, HistoryCoverage, HistoryRow};
use serde_json::Value;

#[test]
fn read_cards_do_not_modify_model_data_or_copy_refs() {
    use crate::agent::protocol::ToolOutput;
    use serde_json::json;
    for (name, scope, source, kind) in [
        ("get_schedule", "", "courses", Kind::Schedule),
        ("get_schedule", "", "exams", Kind::Exams),
        ("get_schedule", "", "agenda", Kind::Event),
        ("get_schedule", "", "spoc", Kind::Assignments),
        ("get_library_loans", "", "", Kind::Loans),
        ("get_spaces", "free_classrooms", "", Kind::Classrooms),
        ("get_spaces", "venues", "", Kind::Venues),
        ("get_spaces", "library_seats", "", Kind::Seats),
        ("get_spaces", "my_bookings", "", Kind::Bookings),
        ("get_academic_info", "courses", "", Kind::Academic),
        ("get_academic_info", "grades", "", Kind::Grades),
        ("get_academic_info", "evaluations", "", Kind::Evaluations),
        ("get_academic_info", "boya_enrolled", "", Kind::Boya),
    ] {
        let data = json!({"items":[{"title":"数学","source":source,"ref":"obj_123","due_date":"2026-12-12"}]});
        let mut projection = ToolProjection::new(ToolOutput::ok(data.clone())).unwrap();
        projection.attach_read_cards(name, &json!({"scope":scope}));
        assert_eq!(projection.model_view.data, Some(data));
        let [UiCard::Read(card)] = projection.ui_cards.as_slice() else {
            panic!()
        };
        assert_eq!(card.kind, kind);
        assert_eq!(card.rows[0].title, "数学 · 应还2026-12-12");
    }
}

impl ToolProjection {
    pub(crate) fn attach_read_cards(&mut self, name: &str, args: &Value) {
        let Some(items) = self
            .model_view
            .data
            .as_ref()
            .and_then(|data| data["items"].as_array())
        else {
            return;
        };
        let mut groups: Vec<(Kind, Vec<HistoryRow>)> = Vec::new();
        for item in items {
            let kind = match name {
                "get_schedule" => match item["source"].as_str() {
                    Some("exams") => Kind::Exams,
                    Some("spoc" | "judge") => Kind::Assignments,
                    Some("agenda") => Kind::Event,
                    Some("bookings") => Kind::Bookings,
                    _ => Kind::Schedule,
                },
                "get_library_loans" => Kind::Loans,
                "get_spaces" => match args["scope"].as_str() {
                    Some("free_classrooms") => Kind::Classrooms,
                    Some("library_seats") => Kind::Seats,
                    Some("my_bookings") => Kind::Bookings,
                    _ => Kind::Venues,
                },
                "get_academic_info" => match args["scope"].as_str() {
                    Some("grades" | "credits") => Kind::Grades,
                    Some("evaluations") => Kind::Evaluations,
                    Some("boya_available" | "boya_enrolled" | "boya_progress") => Kind::Boya,
                    _ => Kind::Academic,
                },
                _ => return,
            };
            let title = description(kind, item);
            if title.is_empty() {
                continue;
            }
            let row = HistoryRow {
                title,
                ..HistoryRow::default()
            };
            if let Some((_, rows)) = groups.iter_mut().find(|entry| entry.0 == kind) {
                rows.push(row);
            } else {
                groups.push((kind, vec![row]));
            }
        }
        for (kind, rows) in groups {
            self.read_card(kind, rows);
        }
    }

    pub(super) fn read_card(&mut self, kind: Kind, mut rows: Vec<HistoryRow>) {
        if rows.is_empty() {
            return;
        }
        let info = self.model_view.coverage.as_ref();
        let coverage = if info.is_some_and(|value| value.stale) {
            HistoryCoverage::Stale
        } else if rows.len() > 20 || info.is_some_and(|value| value.state == CoverageState::Partial)
        {
            HistoryCoverage::Partial
        } else {
            HistoryCoverage::Complete
        };
        rows.truncate(20);
        self.ui_cards.push(UiCard::Read(HistoryCardView {
            kind,
            rows,
            linked: false,
            coverage: Some(coverage),
            fetched_at_ms: chrono::Utc::now().timestamp_millis(),
        }));
    }
}

fn description(kind: Kind, item: &Value) -> String {
    let mut fields = Vec::new();
    for (key, label) in [
        ("title", ""),
        ("name", ""),
        ("course", ""),
        ("category", ""),
        ("term", ""),
        ("teacher", ""),
        ("start", ""),
        ("end", "至"),
        ("due", "截止"),
        ("due_date", "应还"),
        ("remaining_renewals", "可续借次数"),
        ("location", ""),
        ("building", ""),
        ("campus", ""),
        ("score", "成绩"),
        ("credits", "学分"),
        ("credit", "学分"),
        ("total_credits", "总学分"),
        ("gpa", "绩点"),
        ("completed", "已完成"),
        ("required", "要求"),
    ] {
        let value = &item[key];
        if let Some(text) = value.as_str().filter(|text| !text.is_empty()) {
            fields.push(format!("{label}{text}"));
        } else if value.is_number() {
            fields.push(format!("{label}{value}"));
        }
    }
    for (key, yes, no) in [
        ("evaluated", "已评教", "未评教"),
        ("overdue", "已逾期", "未逾期"),
    ] {
        if let Some(value) = item[key].as_bool() {
            fields.push(if value { yes } else { no }.into());
        }
    }
    if let Some(status) = item["status"].as_str().filter(|status| !status.is_empty()) {
        fields.push(
            match status {
                "pending" => "待完成",
                "submitted" => "已提交",
                "scheduled" => "已安排",
                "completed" => "已完成",
                "hidden" => "已隐藏",
                "unknown" => "状态未知",
                other => other,
            }
            .into(),
        );
    }
    if matches!(kind, Kind::Seats | Kind::Venues) && item["eligible"] == true {
        fields.push("可预约".into());
    }
    fields.join(" · ").chars().take(96).collect()
}
