use crate::agent::protocol::{CoverageState, ToolProjection, UiCard};
use crate::{HistoryCardKind as Kind, HistoryCardView, HistoryCoverage, HistoryRow};
use serde_json::Value;

#[test]
fn read_cards_do_not_modify_model_data_or_copy_refs() {
    use crate::agent::protocol::ToolOutput;
    use serde_json::json;
    for (name, scope, source, kind) in [
        ("agenda_schedule", "", "courses", Kind::Schedule),
        ("agenda_schedule", "", "exams", Kind::Exams),
        ("agenda_schedule", "", "agenda", Kind::Event),
        ("agenda_schedule", "", "spoc", Kind::Assignments),
        ("library_loans", "", "", Kind::Loans),
        ("spaces_search", "free_classrooms", "", Kind::Classrooms),
        ("spaces_search", "venues", "", Kind::Venues),
        ("spaces_search", "library_seats", "", Kind::Seats),
        ("spaces_bookings", "", "", Kind::Bookings),
        ("academic_query", "courses", "", Kind::Academic),
        ("academic_query", "attendance", "", Kind::Academic),
        ("academic_query", "grades", "", Kind::Grades),
        ("academic_query", "evaluations", "", Kind::Evaluations),
        ("academic_query", "boya_enrolled", "", Kind::Boya),
    ] {
        let data = json!({"items":[{"title":"数学","source":source,"ref":"obj_123","due_date":"2026-12-12"}]});
        let mut projection = ToolProjection::new(ToolOutput::ok(data.clone())).unwrap();
        projection.attach_read_cards(name, &json!({"scope":scope}));
        assert_eq!(projection.model_view.data, Some(data));
        let [UiCard::Read(card)] = projection.ui_cards.as_slice() else {
            panic!()
        };
        assert_eq!(card.kind, kind);
        assert_eq!(card.rows[0].title, "数学");
        assert_eq!(card.rows[0].date.unwrap().to_string(), "2026-12-12");
    }
}

impl ToolProjection {
    pub(crate) fn attach_read_cards(&mut self, name: &str, args: &Value) {
        let Some(data) = self.model_view.data.as_ref() else {
            return;
        };
        let items = data["items"].as_array().map_or(&[][..], Vec::as_slice);
        if name == "academic_query"
            && args["scope"] == "grades"
            && items.is_empty()
            && args["summary_only"] == true
        {
            let summaries = data["term_summaries"]
                .as_array()
                .filter(|rows| !rows.is_empty())
                .map_or_else(|| std::slice::from_ref(&data["statistics"]), Vec::as_slice);
            let rows = summaries
                .iter()
                .filter(|row| row.is_object())
                .filter_map(|row| structured_row(Kind::Grades, row))
                .collect();
            self.read_card(Kind::Grades, rows);
            return;
        }
        if name == "campus_info" {
            let mut rows = vec![];
            if let Some(card) = data.get("campus_card").or_else(|| {
                (args["scope"] == "campus_card")
                    .then(|| items.first())
                    .flatten()
            }) {
                let mut card = card.clone();
                card["title"] = Value::from("校园卡");
                rows.extend(structured_row(Kind::Academic, &card));
            }
            if args["scope"] == "exercise_records" {
                rows.extend(items.iter().filter_map(exercise_row));
            }
            if args["scope"] == "fitness" {
                rows.extend(
                    items
                        .iter()
                        .filter_map(|item| structured_row(Kind::Academic, item)),
                );
            }
            self.read_card(Kind::Academic, rows);
            return;
        }
        let mut groups: Vec<(Kind, Vec<HistoryRow>)> = Vec::new();
        if name == "spaces_search"
            && args["scope"] == "library_seats"
            && let Some(summaries) = data["summaries"].as_array()
        {
            let mut rows = Vec::new();
            for row in summaries.iter().filter_map(summary_row) {
                if !rows.contains(&row) {
                    rows.push(row);
                }
            }
            groups.push((Kind::Seats, rows));
        }
        for item in items {
            let kind = match name {
                "agenda_schedule" => match item["source"].as_str() {
                    Some("exams") => Kind::Exams,
                    Some("spoc" | "judge") => Kind::Assignments,
                    Some("agenda") => Kind::Event,
                    Some("bookings") => Kind::Bookings,
                    _ => Kind::Schedule,
                },
                "spaces_bookings" => Kind::Bookings,
                "library_loans" => Kind::Loans,
                "spaces_search" => match args["scope"].as_str() {
                    Some("free_classrooms") => Kind::Classrooms,
                    Some("library_seats") => Kind::Seats,
                    _ => Kind::Venues,
                },
                "academic_query" => match args["scope"].as_str() {
                    Some("grades") => Kind::Grades,
                    Some("evaluations") => Kind::Evaluations,
                    Some("boya_available" | "boya_enrolled" | "boya_progress") => Kind::Boya,
                    _ => Kind::Academic,
                },
                _ => return,
            };
            let Some(row) = structured_row(kind, item) else {
                continue;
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

fn summary_row(item: &Value) -> Option<HistoryRow> {
    let library = item["library"].as_str()?;
    let free = item["free_num"].as_i64()?;
    let total = item["total_num"].as_i64()?;
    let title = match item["storey"].as_str().filter(|name| !name.is_empty()) {
        Some(name) => format!("{library} · {name}"),
        None => library.to_owned(),
    };
    Some(HistoryRow {
        title,
        subtitle: Some(format!("剩余 {free} / {total} 座")),
        badge: Some(
            if free > 0 {
                "有座"
            } else if total > 0 {
                "已满"
            } else {
                "余量未知"
            }
            .into(),
        ),
        available: (total > 0 || free > 0).then_some(free > 0),
        ..HistoryRow::default()
    })
}

fn exercise_row(item: &Value) -> Option<HistoryRow> {
    let time = |key: &str| chrono::NaiveDateTime::parse_from_str(item[key].as_str()?, "%F %R").ok();
    Some(HistoryRow {
        title: item["item"].as_str()?.into(),
        subtitle: item["place"].as_str().map(str::to_owned),
        start: time("start_time"),
        end: time("end_time"),
        ..HistoryRow::default()
    })
}

fn format_number(value: f64) -> String {
    let rounded = format!("{value:.2}");
    let text = rounded.trim_end_matches('0').trim_end_matches('.');
    if text == "-0" {
        "0".into()
    } else {
        text.into()
    }
}
#[test]
fn card_numbers_use_at_most_two_decimal_places() {
    for (value, expected) in [
        (23.700_000_000_000_003, "23.7"),
        (-0.0, "0"),
        (-0.001, "0"),
        (100.0, "100"),
        (3.456, "3.46"),
    ] {
        assert_eq!(format_number(value), expected);
    }
    let item =
        serde_json::json!({"title":"校园卡","balance":{"value":"23.700000000000003","unit":"元"}});
    assert_eq!(
        structured_row(Kind::Academic, &item)
            .unwrap()
            .subtitle
            .as_deref(),
        Some("余额 23.7元")
    );
}
fn subtitle(item: &Value, title: &str) -> Option<String> {
    let mut fields = Vec::new();
    for (key, label) in [
        ("building", ""),
        ("campus", ""),
        ("location", ""),
        ("course", ""),
        ("teacher", ""),
        ("category", ""),
        ("term", ""),
        ("balance", "余额 "),
        ("score", "成绩 "),
        ("credits", "学分 "),
        ("credit", "学分 "),
        ("total_credits", "总学分 "),
        ("gpa", "GPA "),
        ("arithmetic_average", "均分 "),
        ("weighted_average", "加权均分 "),
        ("course_count", "课程数 "),
        ("result", "表现 "),
        ("level", "等级 "),
        ("completed", "已完成 "),
        ("required", "要求 "),
    ] {
        let value = match &item[key] {
            Value::Object(amount) if key == "balance" => {
                let Some(raw) = amount["value"].as_str() else {
                    continue;
                };
                let number = raw
                    .parse::<f64>()
                    .ok()
                    .filter(|value| value.is_finite())
                    .map_or_else(|| raw.to_owned(), format_number);
                format!("{number}{}", amount["unit"].as_str().unwrap_or_default())
            }
            Value::String(text)
                if matches!(
                    key,
                    "score" | "gpa" | "balance" | "credits" | "credit" | "total_credits"
                ) && let Ok(value) = text.trim().parse::<f64>()
                    && value.is_finite() =>
            {
                format_number(value)
            }
            Value::String(text) if !text.trim().is_empty() => text.trim().to_owned(),
            Value::Number(number) if number.is_f64() => format_number(number.as_f64()?),
            Value::Number(number) => number.to_string(),
            _ => continue,
        };
        let field = format!("{label}{value}");
        if field != title && !fields.contains(&field) {
            fields.push(field);
        }
    }
    (!fields.is_empty()).then(|| fields.join(" · "))
}
fn structured_row(kind: Kind, item: &Value) -> Option<HistoryRow> {
    let title = [
        "title",
        "name",
        "course",
        "category",
        "item",
        "term_name",
        "term",
    ]
    .into_iter()
    .find_map(|key| {
        item[key]
            .as_str()
            .map(str::trim)
            .filter(|text| !text.is_empty())
    })
    .or_else(|| (kind == Kind::Grades).then_some("成绩统计"))?;
    let subtitle = subtitle(item, title);
    let available = item["available"].as_bool().or_else(|| {
        if matches!(kind, Kind::Seats | Kind::Venues) {
            item["eligible"].as_bool()
        } else {
            None
        }
    });
    let badge = if let Some(evaluated) = item["evaluated"].as_bool() {
        Some(if evaluated { "已评教" } else { "未评教" })
    } else if item["overdue"] == true {
        Some("已逾期")
    } else {
        match item["status"].as_str().map(str::trim) {
            Some("available") => Some("可选"),
            Some("enrolled") => Some("已选"),
            Some("pending") => Some("待完成"),
            Some("submitted") => Some("已提交"),
            Some("scheduled") => Some("已安排"),
            Some("completed") => Some("已完成"),
            Some("hidden") => Some("已隐藏"),
            Some("unknown") => Some("状态未知"),
            Some("") | None => available.map(|free| if free { "可预约" } else { "不可预约" }),
            other => other,
        }
    };
    let time = |key: &str| item[key].as_str()?.parse::<chrono::NaiveDateTime>().ok();
    Some(HistoryRow {
        title: title.into(),
        subtitle,
        badge: badge.map(str::to_owned),
        start: time("start"),
        end: time("end").or_else(|| time("due")),
        date: ["due_date", "date"]
            .into_iter()
            .find_map(|key| item[key].as_str()?.parse().ok()),
        remaining: item["remaining_renewals"]
            .as_u64()
            .and_then(|number| number.try_into().ok()),
        not_arranged: item["not_arranged"] == true,
        available,
        ..HistoryRow::default()
    })
}

#[test]
fn seats_show_summaries_before_timed_rows_with_one_badge() {
    use crate::agent::protocol::ToolOutput;
    use serde_json::json;
    let data = json!({"summaries":[{"library":"主馆","storey":"三层","free_num":42,"total_num":120}],
        "items":[{"title":"01","building":"主馆","status":"可预约","eligible":true,
        "start":"2026-12-21T07:30:00","end":"2026-12-21T22:30:00"}]});
    let mut projection = ToolProjection::new(ToolOutput::ok(data)).unwrap();
    projection.attach_read_cards("spaces_search", &json!({"scope":"library_seats"}));
    let [UiCard::Read(card)] = projection.ui_cards.as_slice() else {
        panic!()
    };
    assert_eq!(card.rows[0].title, "主馆 · 三层");
    assert_eq!(card.rows[0].subtitle.as_deref(), Some("剩余 42 / 120 座"));
    let seat = &card.rows[1];
    assert_eq!(seat.title, "01");
    assert_eq!(seat.badge.as_deref(), Some("可预约"));
    assert_eq!(seat.subtitle.as_deref(), Some("主馆"));
    assert!(seat.start.unwrap() < seat.end.unwrap());
}

#[test]
fn grade_summary_cards_use_terms_or_overall_statistics() {
    use serde_json::json;
    let totals = json!({"gpa":3.456,"total_credits":16.0,"arithmetic_average":87.0});
    for terms in [json!([]), json!([totals])] {
        let mut projection = ToolProjection::new(crate::agent::protocol::ToolOutput::ok(
            json!({"items":[],"statistics":totals,"term_summaries":terms}),
        ))
        .unwrap();
        projection.attach_read_cards(
            "academic_query",
            &json!({"scope":"grades","summary_only":true}),
        );
        let [UiCard::Read(card)] = projection.ui_cards.as_slice() else {
            panic!()
        };
        assert_eq!(card.kind, Kind::Grades);
        assert_eq!(
            card.rows[0].subtitle.as_deref(),
            Some("总学分 16 · GPA 3.46 · 均分 87")
        );
    }
}
