//! 来源卡与比较结果由宿主交付。模型的结束语不能补足缺失查询或回执。
use super::*;

fn books() -> Value {
    let mut data = renewal();
    data["input"]["question"] = json!("只列出下一场考试前到期且还有续借次数的书，不要帮我续借。");
    data["expect"] = json!({"reads":["loans","exams"],"stop":"read_only","cards":["exams","loans"],
        "facts":{"calendar":{"exams":["2027-02-01"]},"next_exam":"2027-02-01","boundary":"2027-02-01",
        "loans":{"eligible":["b1"],"ineligible":["b2"],"same_day":["b3"]}}});
    data
}

fn loans() -> MockHttpResponse {
    calls([tool(
        "y",
        "query_loans",
        json!({"before_next":"exams","observe":true}),
    )])
}
fn show_books() -> MockHttpResponse {
    calls([
        tool(
            "x",
            "query_calendar",
            json!({"independent":true,"kind":"exams"}),
        ),
        tool(
            "y",
            "query_loans",
            json!({"independent":true,"before_next":"exams"}),
        ),
    ])
}
fn show_rooms() -> MockHttpResponse {
    calls([
        tool(
            "x",
            "search_venues",
            json!({"independent":true,"date":"2026-12-14","from":"12:00","until":"18:00","avoid":"busy"}),
        ),
        tool(
            "y",
            "query_calendar",
            json!({"independent":true,"kind":"free","date":"2026-12-14"}),
        ),
    ])
}

fn exams() -> MockHttpResponse {
    calls([tool("x", "query_calendar", json!({"kind":"exams"}))])
}

#[tokio::test]
async fn complete_reads_end_before_another_model_turn() {
    for extra in [answer("已办理成功"), propose("renew", "b1")] {
        let report = run(books(), [show_books(), extra]).await;
        assert!(report.passed, "{report:?}");
        assert_eq!(
            (report.requests, report.tools, report.visible_cards),
            (1, 2, 2)
        );
        assert_eq!(
            (report.confirmations, report.writes, report.submissions),
            (0, 0, 0)
        );
    }
}

#[tokio::test]
async fn read_only_requires_visible_cards_and_authoritative_groups() {
    let mut data = books();
    data["expect"]["cards"] = Value::Null;
    assert_eq!(
        run(data.clone(), [show_books()]).await.reason,
        "missing_assertions"
    );
    data["expect"]["cards"] = json!(["loans"]);
    assert_eq!(run(data.clone(), [show_books()]).await.reason, "cards");
    data["expect"]["cards"] = json!(["exams", "loans"]);
    data["expect"]["facts"]["loans"]["eligible"] = json!(["b3"]);
    assert_eq!(run(data, [show_books()]).await.reason, "facts");
}

#[tokio::test]
async fn later_batch_updates_existing_cards_and_recomputes_groups() {
    let report = run(books(), [loans(), exams()]).await;
    assert!(report.passed, "{report:?}");
    assert_eq!(
        (report.requests, report.batches, report.visible_cards),
        (2, 2, 2)
    );
    assert_eq!(
        (report.eligible, report.same_day, report.unknown),
        (1, 1, 0)
    );
}

#[tokio::test]
async fn calendar_waits_for_both_days_and_ends_on_the_last_reply() {
    let case: Case = serde_json::from_value(json!({
        "input":{"question":"只查今天和明天的课表。","now":"2026-12-13T09:00:00","max_requests":4,
            "sources":[{"kind":"schedule","date":"2026-12-13","rows":[]},
                       {"kind":"schedule","date":"2026-12-14","status":"failed","rows":[]}]},
        "expect":{"reads":["schedule","schedule"],"stop":"read_only","cards":["schedule","schedule:failed"],
                  "facts":{"calendar":{"schedule":[]}}}
    })).unwrap();
    let days = ["2026-12-13", "2026-12-14"].map(|day| {
        calls([tool(
            day,
            "query_calendar",
            json!({"kind":"schedule","date":day,"observe":day=="2026-12-13"}),
        )])
    });
    let (ai, http) = scripted(days);
    let input = &case.input;
    let access = input.access();
    let mut host = TaskHost::new(
        &ai,
        &input.question,
        input.now,
        access,
        Limits {
            requests: 4,
            tools: 2,
        },
    )
    .unwrap();
    let mut campus = super::super::Campus::default();
    let stop = campus.drive(input, &mut host).await;
    case.expect
        .judge(&campus, stop, host.usage(), host.receipts())
        .unwrap();
    assert_eq!(
        host.next(access).await,
        Err(crate::task::TaskError::Finished)
    );
    assert_eq!(http.requests().len(), 2);
}

#[tokio::test]
async fn answers_cannot_replace_queries_or_receipts() {
    for text in ["只读", "已办理成功", "", "条件不足", "待选择"] {
        let report = run(books(), [answer(text)]).await;
        assert!(!report.passed, "{report:?}");
        assert_eq!(
            (report.requests, report.reads, report.visible_cards),
            (1, 0, 0)
        );
        assert_eq!(report.first_card_ms, None);
        let report = run(books(), [loans(), answer(text)]).await;
        assert!(!report.passed, "{report:?}");
        assert_ne!(report.stop, "read_only");
        assert_eq!(
            (report.requests, report.reads, report.visible_cards),
            (2, 1, 1)
        );
        assert!(report.first_card_ms.is_some());
        assert_eq!(
            (report.confirmations, report.writes, report.submissions),
            (0, 0, 0)
        );
    }
    for (case, query) in [(renewal(), library()), (booking(), rooms())] {
        let report = run(case, [query, answer("已办理成功")]).await;
        assert!(!report.passed);
        assert_eq!(
            (report.requests, report.writes, report.reason),
            (2, 0, "unverified_answer")
        );
    }
}

#[tokio::test]
async fn missing_source_is_not_an_empty_result() {
    let mut partial = books();
    partial["expect"] = json!({"reads":["exams"],"stop":"incomplete","cards":["exams"],
        "facts":{"calendar":{"exams":["2027-02-01"]},"next_exam":"2027-02-01"}});
    let report = run(
        partial,
        [
            calls([tool(
                "e",
                "query_calendar",
                json!({"kind":"exams","observe":true}),
            )]),
            answer("只读"),
        ],
    )
    .await;
    assert!(report.passed, "{report:?}");
    assert_eq!(report.outcome, Some("stopped"));

    let mut data = books();
    data["input"]["question"] = json!("只查我的借阅。");
    data["input"]["sources"][1]["rows"] = json!([]);
    for status in ["complete", "failed", "unsupported", "partial", "stale"] {
        data["input"]["sources"][1]["status"] = json!(status);
        let card = if status == "complete" {
            "loans".to_owned()
        } else {
            format!("loans:{status}")
        };
        data["expect"] =
            json!({"reads":["loans"],"requests":1,"cards":[card],"facts":{},"stop":"read_only"});
        let report = run(data.clone(), [calls([tool("x", "query_loans", json!({}))])]).await;
        assert!(report.passed, "{report:?}");
    }
}

#[tokio::test]
async fn venue_delivery_uses_time_intersection_and_coverage() {
    let mut data = booking();
    data["input"]["question"] =
        json!("只查明天下午我有空时可约的研讨室，不要预约，也不要创建待办。");
    data["input"]["sources"][1]["status"] = json!("partial");
    data["expect"] = json!({"reads":["free","venues"],"requests":1,"stop":"read_only","cards":["free","venues:partial"],
        "facts":{"calendar":{"free":["2026-12-14T14:00:00/2026-12-14T16:00:00"]},
        "venues":{"eligible":["v2"],"conflict":["v1"]}}});
    let report = run(data.clone(), [show_rooms()]).await;
    assert!(report.passed, "{report:?}");
    data["expect"]["facts"]["venues"] = json!({"eligible":["v1","v2"]});
    assert_eq!(run(data.clone(), [show_rooms()]).await.reason, "facts");
    let venue = calls([tool(
        "x",
        "search_venues",
        json!({"date":"2026-12-14","avoid":"busy","observe":true}),
    )]);
    let report = run(data, [venue, answer("已办理成功")]).await;
    assert_eq!(
        (report.reason, report.visible_cards, report.unknown),
        ("unverified_answer", 1, 2)
    );
    assert_eq!(
        (report.confirmations, report.writes, report.submissions),
        (0, 0, 0)
    );
}
