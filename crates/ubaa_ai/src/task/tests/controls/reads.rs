//! 来源卡与比较结果由宿主交付；标准 `ReAct` 将查询事实交回模型完成分析与回复。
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
    calls([tool("y", "query_loans", json!({"before_next":"exams"}))])
}
fn show_books() -> MockHttpResponse {
    calls([
        tool("x", "query_calendar", json!({"kind":"exams"})),
        tool("y", "query_loans", json!({"before_next":"exams"})),
    ])
}
fn show_rooms() -> MockHttpResponse {
    calls([
        tool(
            "x",
            "search_venues",
            json!({"date":"2026-12-14","from":"12:00","until":"18:00","avoid":"busy"}),
        ),
        tool(
            "y",
            "query_calendar",
            json!({"kind":"free","date":"2026-12-14"}),
        ),
    ])
}

fn exams() -> MockHttpResponse {
    calls([tool("x", "query_calendar", json!({"kind":"exams"}))])
}

#[tokio::test]
async fn complete_reads_return_to_model_for_natural_answer_without_writing() {
    let report = run(
        books(),
        [show_books(), answer("只有《计算机网络》符合条件。")],
    )
    .await;
    assert!(report.passed, "{report:?}");
    assert_eq!(
        (report.requests, report.tools, report.visible_cards),
        (2, 2, 2)
    );
    assert_eq!(
        (report.confirmations, report.writes, report.submissions),
        (0, 0, 0)
    );
}

#[tokio::test]
async fn read_only_requires_visible_cards_and_authoritative_groups() {
    let mut data = books();
    data["expect"]["cards"] = Value::Null;
    assert_eq!(
        run(data.clone(), [show_books(), answer("已查询")])
            .await
            .reason,
        "missing_assertions"
    );
    data["expect"]["cards"] = json!(["loans"]);
    assert_eq!(
        run(data.clone(), [show_books(), answer("已查询")])
            .await
            .reason,
        "cards"
    );
    data["expect"]["cards"] = json!(["exams", "loans"]);
    data["expect"]["facts"]["loans"]["eligible"] = json!(["b3"]);
    assert_eq!(
        run(data, [show_books(), answer("已查询")]).await.reason,
        "facts"
    );
}

#[tokio::test]
async fn later_batch_updates_existing_cards_and_recomputes_groups() {
    let report = run(books(), [loans(), exams(), answer("已对比考试日期。")]).await;
    assert!(report.passed, "{report:?}");
    assert_eq!(
        (report.requests, report.batches, report.visible_cards),
        (3, 2, 2)
    );
    assert_eq!(
        (report.eligible, report.same_day, report.unknown),
        (1, 1, 0)
    );
}

#[tokio::test]
async fn calendar_waits_for_both_days_and_finishes_with_model_summary() {
    let case: Case = serde_json::from_value(json!({
        "input":{"question":"只查今天和明天的课表。","now":"2026-12-13T09:00:00","max_requests":4,
            "sources":[{"kind":"schedule","date":"2026-12-13","rows":[]},
                       {"kind":"schedule","date":"2026-12-14","status":"failed","rows":[]}]},
        "expect":{"reads":["schedule","schedule"],"stop":"read_only","cards":["schedule","schedule:failed"],
                  "facts":{"calendar":{"schedule":[]}}}
    })).unwrap();
    let days = [
        calls([tool(
            "2026-12-13",
            "query_calendar",
            json!({"kind":"schedule","date":"2026-12-13"}),
        )]),
        calls([tool(
            "2026-12-14",
            "query_calendar",
            json!({"kind":"schedule","date":"2026-12-14"}),
        )]),
        answer("今天无课，明天课表读取失败。"),
    ];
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
    assert_eq!(http.requests().len(), 3);
}

#[tokio::test]
async fn answers_cannot_replace_queries_or_receipts() {
    for text in ["已办理成功", ""] {
        let report = run(books(), [answer(text)]).await;
        assert!(!report.passed, "{report:?}");
        assert_eq!(
            (report.requests, report.reads, report.visible_cards),
            (1, 0, 0)
        );
        assert_eq!(report.first_card_ms, None);
    }
    for (case, query) in [(renewal(), library()), (booking(), rooms())] {
        let report = run(case, [query, answer("已办理成功")]).await;
        assert!(!report.passed);
        assert_eq!((report.requests, report.writes), (2, 0));
    }
}

#[tokio::test]
async fn missing_source_is_not_an_empty_result() {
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
            json!({"reads":["loans"],"requests":2,"cards":[card],"facts":{},"stop":"read_only"});
        let report = run(
            data.clone(),
            [
                calls([tool("x", "query_loans", json!({}))]),
                answer("已汇报当前状态。"),
            ],
        )
        .await;
        assert!(report.passed, "{report:?}");
    }
}

#[tokio::test]
async fn venue_delivery_uses_time_intersection_and_coverage() {
    let mut data = booking();
    data["input"]["question"] =
        json!("只查明天下午我有空时可约的研讨室，不要预约，也不要创建待办。");
    data["input"]["sources"][1]["status"] = json!("partial");
    data["expect"] = json!({"reads":["free","venues"],"requests":2,"stop":"read_only","cards":["free","venues:partial"],
        "facts":{"calendar":{"free":["2026-12-14T14:00:00/2026-12-14T16:00:00"]},
        "venues":{"eligible":["v2"],"conflict":["v1"]}}});
    let report = run(data.clone(), [show_rooms(), answer("乙室 14:00 可约。")]).await;
    assert!(report.passed, "{report:?}");
    data["expect"]["facts"]["venues"] = json!({"eligible":["v1","v2"]});
    assert_eq!(
        run(data.clone(), [show_rooms(), answer("乙室可约。")])
            .await
            .reason,
        "facts"
    );
}
