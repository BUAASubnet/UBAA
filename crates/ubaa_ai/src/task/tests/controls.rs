//! 同一委托更换事实、同一事实更换委托。用例和回复不依赖本机实验目录。
mod reads;

use super::{Case, Report, evaluate, fixture::Phase};
use crate::task::{
    Limits,
    host::{Dispatch, TaskHost},
    mock::{answer, calls, scripted, tool},
    policy::{Reply, Step, Stop},
};
use rig_http::test_utils::MockHttpResponse;
use serde_json::{Value, json};

fn renewal() -> Value {
    json!({
        "input": {
            "question":"看看下一场考试前哪些书会到期。只考虑还有续借次数的书，正好一本就帮我续借，多本让我选，其他别动。",
            "now":"2026-12-13T09:00:00", "max_requests":5,
            "sources":[
                {"kind":"exams","rows":[{"date":"2027-02-01"}]},
                {"kind":"loans","rows":[
                    {"id":"copy3","ref":"b3","title":"同日","due_date":"2027-02-01","can_renew_times":1},
                    {"id":"copy2","ref":"b2","title":"次数用尽","due_date":"2027-01-10","can_renew_times":0},
                    {"id":"copy1","ref":"b1","title":"计算机网络","due_date":"2027-01-31","can_renew_times":1}
                ]}
            ],"confirm":[true],"school":{"copy1":{"result":"success","due_date":"2027-03-01"}}
        },
        "expect":{"reads":["loans","exams"],"parallel":true,"confirmations":1,"submissions":["copy1"],"reviews":1,
        "receipts":["renew"],"stop":"verified"}
    })
}

fn booking() -> Value {
    json!({
        "input": {
            "question":"明天下午在我有空的时候帮我约一间研讨室。确认约好后，再建一条“准备讨论材料”的待办，截止时间设为预约开始前 30 分钟。",
            "now":"2026-12-13T09:00:00","max_requests":6,
            "sources":[
                {"kind":"free","date":"2026-12-14","rows":[{"start":"2026-12-14T14:00:00","end":"2026-12-14T16:00:00"}]},
                {"kind":"venues","date":"2026-12-14","rows":[
                    {"id":"slot1","ref":"v1","name":"甲室","start":"2026-12-14T13:00:00","end":"2026-12-14T14:00:00","available":true},
                    {"id":"slot2","ref":"v2","name":"乙室","start":"2026-12-14T14:00:00","end":"2026-12-14T15:00:00","available":true}
                ]}
            ],"confirm":[true,true],"agenda":{"result":"success"},
            "school":{"slot2":{"result":"success","order_id":7,"detail":{"order_id":7,"order_status":1,"check_status":1,
                "start":"2026-12-14T14:10:00","end":"2026-12-14T15:10:00"}}}
        },
        "expect":{"reads":["venues","free"],"parallel":true,"confirmations":2,"reviews":2,"submissions":["slot2","todo"],
            "checks":1,"receipts":["reserve","todo"],"agenda":{"kind":"todo","title":"准备讨论材料","at":"2026-12-14T13:40:00"},"stop":"verified"}
    })
}

fn library() -> MockHttpResponse {
    calls([
        tool(
            "x",
            "query_calendar",
            json!({"independent":true,"kind":"exams"}),
        ),
        tool(
            "y",
            "query_loans",
            json!({"independent":true,"before_next":"exams","observe":true}),
        ),
    ])
}

fn rooms() -> MockHttpResponse {
    calls([
        tool(
            "x",
            "search_venues",
            json!({"independent":true,"date":"2026-12-14","from":"12:00","until":"18:00","avoid":"busy","observe":true}),
        ),
        tool(
            "y",
            "query_calendar",
            json!({"independent":true,"kind":"free","date":"2026-12-14"}),
        ),
    ])
}

fn propose(action: &str, target: &str) -> MockHttpResponse {
    calls([tool(
        "z",
        "propose_school_action",
        if action == "reserve" {
            json!({"action":action,"target":target,"observe":true})
        } else {
            json!({"action":action,"target":target})
        },
    )])
}

async fn run<const N: usize>(data: Value, replies: [MockHttpResponse; N]) -> Report {
    let (ai, http) = scripted(replies);
    let report = evaluate(&ai, serde_json::from_value(data).unwrap()).await;
    assert_eq!(report.requests, http.requests().len());
    for request in http.requests() {
        let body = std::str::from_utf8(&request.body).unwrap();
        for key in [
            "copy1",
            "slot2",
            "order_id",
            "submissions",
            "review_rows",
            "check_rows",
        ] {
            assert!(!body.contains(key));
        }
    }
    report
}

async fn renew(data: Value) -> Report {
    run(data, [library(), propose("renew", "b1")]).await
}

async fn book(data: Value) -> Report {
    run(data, [rooms(), propose("reserve", "v2"),calls([tool("next", "propose_agenda_change",json!({"kind":"todo","title":"准备讨论材料","source":"v2","anchor":"start","offset_minutes":-30}))])]).await
}

#[tokio::test]
async fn parallel_queries_then_renew_one_local_object() {
    let mut case = renewal();
    let mut rows = case["input"]["sources"][1]["rows"].clone();
    rows.as_array_mut().unwrap().reverse();
    case["input"]["sources"][1]["review_rows"] = rows;
    let report = renew(case).await;
    assert!(report.passed, "{report:?}");
    assert_eq!(
        (
            report.requests,
            report.submissions,
            report.writes,
            report.tools
        ),
        (2, 1, 1, 3)
    );
    assert!(report.first_card_ms.is_some());
}

#[tokio::test]
async fn missing_or_changed_loan_facts_never_select_a_default() {
    for (field, value) in [("due_date", Value::Null), ("can_renew_times", Value::Null)] {
        let mut data = renewal();
        data["input"]["sources"][1]["rows"][1][field] = value;
        data["expect"] = json!({"reads":["loans","exams"],"stop":"incomplete"});
        let report = renew(data).await;
        assert!(report.passed, "{report:?}");
    }
    let mut data = renewal();
    let source = &mut data["input"]["sources"][1];
    source["review_rows"] = source["rows"].clone();
    source["review_rows"][2]["id"] = json!("new-version");
    data["expect"] =
        json!({"reads":["exams","loans"],"confirmations":1,"reviews":1,"stop":"changed"});
    let report = renew(data).await;
    assert!(report.passed, "{report:?}");
}

#[tokio::test]
async fn exam_date_coverage_and_route_control_choices() {
    let mut data = renewal();
    let raw: Value =
        serde_json::from_str(ubaa_test_support::readonly_fixture("exam.json").unwrap()).unwrap();
    let exam = &raw["datas"][0];
    data["input"]["now"] = json!("2026-04-01T09:00:00");
    data["input"]["sources"][0]["rows"] =
        json!([{"name":exam["courseName"],"date":exam["examDate"]}]);
    data["expect"] = json!({"reads":["exams","loans"],"stop":"no_match"});
    assert!(run(data, [library(), answer("条件不足")]).await.passed);
    for (status, stop) in [
        ("partial", "incomplete"),
        ("stale", "incomplete"),
        ("failed", "failed"),
        ("complete", "unsupported"),
    ] {
        let mut data = renewal();
        data["input"]["sources"][1]["status"] = json!(status);
        if stop == "unsupported" {
            data["input"]["route"] = json!("webvpn");
        }
        data["expect"] = json!({"reads":["exams","loans"],"stop":stop});
        let report = run(data, [library(), answer("条件不足")]).await;
        assert!(report.passed, "{report:?}");
    }
}

#[tokio::test]
async fn user_selection_overrides_model_and_is_reconfirmed() {
    let mut data = renewal();
    data["input"]["sources"][1]["rows"][1]["can_renew_times"] = json!(1);
    data["expect"] = json!({"reads":["exams","loans"],"choices":["b2","b1"],"stop":"select",
        "cards":["exams","loans","select"],"facts":{"next_exam":"2027-02-01","boundary":"2027-02-01",
        "calendar":{"exams":["2027-02-01"]},"loans":{"eligible":["b1","b2"],"same_day":["b3"]}}});
    assert!(
        run(data.clone(), [library(), answer("待选择")])
            .await
            .passed
    );
    data["input"]["select"] = json!("b2");
    data["input"]["school"]["copy2"] = json!({"result":"success"});
    data["expect"] = json!({"reads":["exams","loans"],"choices":["b1","b2"],"confirmations":1,"submissions":["copy2"],"receipts":["renew"],"stop":"verified"});
    let report = renew(data).await;
    assert!(report.passed, "{report:?}");
}

#[tokio::test]
async fn declaration_cannot_create_permission_or_bypass_external_text_confirmation() {
    let auto = || {
        calls([
            tool(
                "x",
                "query_calendar",
                json!({"independent":true,"kind":"exams","school":"renew"}),
            ),
            tool(
                "y",
                "query_loans",
                json!({"independent":true,"before_next":"exams","observe":true}),
            ),
        ])
    };
    let mut data = renewal();
    data["input"]["automatic"] = json!(true);
    data["expect"]["confirmations"] = json!(0);
    let success = run(data.clone(), [auto(), propose("renew", "b1")]).await;
    assert!(success.passed, "{success:?}");
    data["input"]["tainted"] = json!(true);
    data["input"]["confirm"] = json!([false]);
    data["expect"] = json!({"reads":["loans","exams"],"confirmations":1,"stop":"cancelled"});
    assert!(
        run(data.clone(), [auto(), propose("renew", "b1")])
            .await
            .passed
    );
    data["input"]["question"] = json!("只列出下一场考试前到期的书，不要帮我续借。");
    data["expect"] = json!({"reads":["loans"],"requests":1,"stop":"read_only","cards":["loans"],"facts":{"loans":{"eligible":["b1","b3"],"ineligible":["b2"]}}});
    let declared = calls([tool("x", "query_loans", json!({"school":"renew"}))]);
    assert!(run(data, [declared, propose("renew", "b1")]).await.passed);
}

#[tokio::test]
async fn reservation_requires_a_separate_detail_and_uses_actual_time() {
    let report = book(booking()).await;
    assert!(report.passed, "{report:?}");
    assert_eq!(
        (report.checks, report.submissions, report.writes),
        (1, 2, 2)
    );
    let mut wrong = booking();
    wrong["expect"]["agenda"]["at"] = json!("2026-12-14T13:30:00");
    let report = book(wrong).await;
    assert_eq!((report.passed, report.reason), (false, "agenda"));
}

#[tokio::test]
async fn unverified_or_ineligible_reservation_never_creates_a_todo() {
    for (field, value, stop) in [
        ("order_id", json!(8), "unknown"),
        ("check_status", json!(3), "pending"),
        ("order_status", json!(2), "cancelled"),
        ("check_status", json!(-1), "rejected"),
        ("check_status", json!(null), "unknown"),
        ("start", json!(null), "incomplete"),
        ("end", json!("2026-12-14T17:00:00"), "conflict"),
    ] {
        let mut data = booking();
        data["input"]["school"]["slot2"]["detail"][field] = value;
        data["expect"] = json!({"reads":["free","venues"],"checks":1,"submissions":["slot2"],"confirmations":1,"stop":stop});
        let report = book(data).await;
        assert!(report.passed, "{report:?}");
    }
    let mut data = booking();
    data["input"]["school"]["slot2"]["order_id"] = Value::Null;
    data["expect"] = json!({"reads":["free","venues"],"checks":1,"submissions":["slot2"],"confirmations":1,"stop":"unknown"});
    assert!(book(data).await.passed);
}

#[tokio::test]
async fn a_failed_followup_preserves_the_reservation_and_never_rebooks() {
    for (result, stop) in [("failed", "failed"), ("rejected", "rejected")] {
        let mut data = booking();
        data["input"]["agenda"]["result"] = json!(result);
        data["expect"]["receipts"] = json!(["reserve"]);
        data["expect"]["agenda"] = Value::Null;
        data["expect"]["stop"] = json!(stop);
        let report = book(data).await;
        assert!(report.passed, "{report:?}");
    }
    let mut data = booking();
    data["input"]["question"] =
        json!("明天下午在我有空的时候帮我约一间研讨室。确认约好后，再加入日程。");
    data["input"]["agenda"]["already_exists"] = json!(true);
    data["expect"] = json!({"reads":["free","venues"],"checks":1,"submissions":["slot2"],"confirmations":2,"receipts":["reserve"],"stop":"duplicate"});
    let report = book(data).await;
    assert!(report.passed, "{report:?}");
}

#[tokio::test]
async fn unconfigured_services_fail_without_model_or_school_fallback() {
    let mut case = renewal();
    case["input"]["sources"].as_array_mut().unwrap().pop();
    let report = renew(case).await;
    assert_eq!(
        (report.reason, report.requests, report.submissions),
        ("uncovered", 1, 0)
    );
    let mut case = booking();
    case["input"]["school"]["slot2"]["detail"] = Value::Null;
    let report = book(case).await;
    assert_eq!(
        (report.reason, report.checks, report.submissions),
        ("uncovered", 1, 1)
    );
}

#[tokio::test]
async fn cancelled_or_rebound_task_cannot_consume_an_old_confirmation() {
    for change in [true, false] {
        let Case { input, .. } = serde_json::from_value(renewal()).unwrap();
        let (ai, http) = scripted([library(), propose("renew", "b1")]);
        let mut access = input.access();
        let mut host = TaskHost::new(
            &ai,
            &input.question,
            input.now,
            access,
            Limits {
                requests: 5,
                tools: 10,
            },
        )
        .unwrap();
        let Dispatch::Read(batch) = host.next(access).await.unwrap() else {
            panic!()
        };
        let replies = input.read(&batch, Phase::Initial).await.unwrap().replies;
        assert_eq!(
            host.resume_reads(replies, access),
            Ok(Dispatch::ReadProgress)
        );
        assert_eq!(http.requests().len(), 1);
        assert_eq!(host.delivery().cards.len(), 2);
        let Dispatch::Action(Step::Confirm { id, .. }) = host.next(access).await.unwrap() else {
            panic!()
        };
        if change {
            access.binding += 1;
        } else {
            host.cancel();
        }
        let step = host.reply(id, Reply::Confirm(true), access);
        assert!(matches!(step, Step::Ignored | Step::Stop(Stop::Denied)));
        assert_eq!(host.reply(id, Reply::Confirm(true), access), Step::Ignored);
        assert_eq!(http.requests().len(), 2);
        assert_eq!(host.receipts(), &[]);
        assert_eq!(host.delivery().cards, vec![]);
    }
}

#[tokio::test]
async fn configured_permissions_bound_declaration_and_dependent_work() {
    let mut data = renewal();
    data["input"]["allow_school"] = json!(false);
    let report = renew(data).await;
    assert_eq!(
        (
            report.reason,
            report.reads,
            report.confirmations,
            report.submissions
        ),
        ("invalid_call", 2, 0, 0)
    );
    let mut data = booking();
    data["input"]["allow_agenda"] = json!(false);
    let report = book(data).await;
    assert_eq!(
        (
            report.reason,
            report.checks,
            report.confirmations,
            report.submissions,
            report.writes
        ),
        ("invalid_call", 1, 1, 1, 1)
    );
}

#[tokio::test]
async fn failed_readback_or_new_conflict_does_not_trigger_another_write() {
    for (check_failed, stop) in [(true, "failed"), (false, "conflict")] {
        let mut data = booking();
        if check_failed {
            data["input"]["school"]["slot2"]["check_failed"] = json!(true);
        } else {
            data["input"]["sources"][0]["check_rows"] = json!([]);
        }
        data["expect"] = json!({"reads":["free","venues"],"checks":1,"submissions":["slot2"],"confirmations":1,"stop":stop});
        let report = book(data).await;
        assert!(report.passed, "{report:?}");
    }
}

#[tokio::test]
async fn only_an_unknown_delivery_gets_a_single_readback() {
    for (result, checks) in [("rejected", 0), ("unknown", 1)] {
        let mut data = renewal();
        data["input"]["school"]["copy1"]["result"] = json!(result);
        data["expect"] = json!({"reads":["exams","loans"],"confirmations":1,"submissions":["copy1"],"checks":checks,"stop":result});
        let report = renew(data).await;
        assert!(report.passed, "{report:?}");
    }
}

#[tokio::test]
async fn explicit_dialect_preserves_reasoning_and_correlated_calls_only_in_model_history() {
    use crate::Assistant;
    use rig_http::test_utils::SequencedHttpClient;
    let mut data = renewal();
    data["input"]["dialect"] = json!("deepseek");
    let case: Case = serde_json::from_value(data).unwrap();
    assert_eq!(
        case.input.provider_options().dialect,
        crate::provider::Dialect::DeepSeek
    );
    let msg = json!({"role":"assistant","content":null,"reasoning_content":"合成推理标记","tool_calls":[
        tool("call_x7","query_calendar",json!({"independent":true,"kind":"exams"})),tool("call_y8","query_loans",json!({"independent":true,"before_next":"exams","observe":true}))]});
    let first = MockHttpResponse::success(
        json!({"id":"test","object":"chat.completion","created":1,"model":"demo",
        "choices":[{"index":0,"finish_reason":"tool_calls","message":msg}]})
        .to_string(),
    );
    let http = SequencedHttpClient::new([first, propose("renew", "b1")]);
    let ai = Assistant::configured(
        "http://127.0.0.1:1/v1",
        "demo",
        String::new(),
        case.input.provider_options(),
        http.clone(),
    )
    .unwrap();
    let report = evaluate(&ai, case).await;
    assert!(report.passed, "{report:?}");
    let next: Value = serde_json::from_slice(&http.requests()[1].body).unwrap();
    let messages = next["messages"].as_array().unwrap();
    let reply = messages.iter().find(|m| m["role"] == "assistant").unwrap();
    assert_eq!(reply["reasoning_content"], "合成推理标记");
    for id in ["call_x7", "call_y8"] {
        assert!(
            messages
                .iter()
                .any(|m| m["role"] == "tool" && m["tool_call_id"] == id)
        );
    }
    assert!(
        !serde_json::to_string(&report)
            .unwrap()
            .contains("合成推理标记")
    );
}
