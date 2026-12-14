use super::*;
use crate::{
    HistorySession, RecordState,
    task::{
        local::{Command, FactEntry, Observation, RecordResult, Status},
        mock::answer,
    },
};
use std::fs;
use ubaa_core::facade::SharedAccountGuard;
use ubaa_test_support::test_temp_dir;

fn body(http: &SequencedHttpClient, index: usize) -> serde_json::Value {
    serde_json::from_slice(&http.requests()[index].body).unwrap()
}
fn results(http: &SequencedHttpClient, index: usize) -> Vec<serde_json::Value> {
    body(http, index)["messages"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|m| m["role"] == "tool")
        .map(|m| serde_json::from_str(m["content"].as_str().unwrap()).unwrap())
        .collect()
}
fn course(id: &str, name: &str) -> MockHttpResponse {
    calls([tool(
        id,
        "propose_course",
        json!({"operation":"bykc_select","terms":[name]}),
    )])
}
fn local_profile() -> TaskAccess {
    let mut p = access();
    p.access.catalog.records = true;
    p.access.catalog.business = true;
    p.access.catalog.planning = true;
    p
}

fn sample_boya_facts() -> Observation {
    let synthetic_phone = format!("{}{}", "138", "00000000");
    Observation::Records(vec![RecordResult {
        state: RecordState::Shown,
        visible: 1,
        range: Some("第 1 页".into()),
        note: Some("详见 https://example.invalid/info?page=1".into()),
        items: vec![FactEntry {
            r#ref: Some("r1".into()),
            title: "逻辑导论".into(),
            detail: format!("周三 14:00 剩余 5 名额 手机 {synthetic_phone}"),
            location: Some("沙河教三 101".into()),
            source: Some("博雅".into()),
        }],
        truncated: false,
    }])
}

#[tokio::test]
async fn 查卡返回脱敏结构化业务事实与办理回执并完成标准react() {
    let mut profile = local_profile();
    profile.categories.push(Category::Boya);
    let (mut task, http) = start(
        "有名额就帮我报名，选上再看看哪天有空",
        &profile,
        [
            calls([
                tool(
                    "local",
                    "query_records",
                    json!({"topic":"boya","only":"逻辑"}),
                ),
                tool("library", "query_loans", json!({})),
            ]),
            calls([tool(
                "elect",
                "propose_course",
                json!({"operation":"bykc_select","target_ref":"r1"}),
            )]),
            calls([tool(
                "calendar",
                "query_calendar",
                json!({"kind":"free","date":"2026-12-15"}),
            )]),
            answer("已报名《逻辑导论》并查好周二空档。"),
        ],
    );
    let (ticket, _) = need(task.next(&profile).await);
    let mut loan = library().remove(1);
    loan.id = 2;
    assert!(matches!(
        task.resume(ticket, Response::Reads(vec![loan]), &profile),
        Event::Delivery(_)
    ));
    let (ticket, request) = need(task.next(&profile).await);
    assert!(matches!(request, Request::Local(Command::Records(_))));
    assert_eq!(
        task.resume(ticket, Response::Local(sample_boya_facts()), &profile),
        Event::Continue
    );
    let (ticket, request) = need(task.next(&profile).await);
    assert!(
        matches!(request, Request::Local(Command::Business(ref b)) if b.target_ref.as_deref() == Some("r1"))
    );
    let observed = results(&http, 1);
    assert_eq!(observed.len(), 2);
    let record_json = observed
        .iter()
        .find(|v| v.get("state") == Some(&json!("shown")))
        .unwrap();
    assert_eq!(record_json["items"][0]["ref"], "r1");
    assert_eq!(record_json["items"][0]["title"], "逻辑导论");
    assert_eq!(record_json["items"][0]["location"], "沙河教三 101");
    // 隐私红线：手机号与 URL 绝不进入模型上下文。
    assert!(
        !record_json
            .to_string()
            .contains(&format!("{}{}", "138", "00000000"))
    );
    assert!(!record_json.to_string().contains("https://"));
    let applied = Observation::Business {
        status: Status::Applied,
        summary: Some("已成功报名《逻辑导论》".into()),
    };
    assert_eq!(
        task.resume(ticket, Response::Local(applied), &profile),
        Event::Continue
    );
    let duplicate = Observation::Business {
        status: Status::Applied,
        summary: None,
    };
    assert_eq!(
        task.resume(ticket, Response::Local(duplicate), &profile),
        Event::Ignored
    );
    let (ticket, req) = need(task.next(&profile).await);
    assert!(matches!(req, Request::Reads(_)));
    assert_eq!(
        results(&http, 2).last(),
        Some(&json!({"status":"applied","summary":"已成功报名《逻辑导论》"}))
    );
    let mut cal = library().remove(0);
    cal.id = 4;
    assert!(matches!(
        task.resume(ticket, Response::Reads(vec![cal]), &profile),
        Event::Delivery(_)
    ));
    assert_eq!(task.next(&profile).await, Event::Finished(Stop::Finished));
    assert_eq!(
        task.take_message().as_deref(),
        Some("已报名《逻辑导论》并查好周二空档。")
    );
    assert_eq!(http.requests().len(), 4);
}

#[tokio::test]
async fn 结果未知锁定写入拒绝可继续回答不同目标可连续提议() {
    let profile = local_profile();
    // 1. Unknown 立即结束并锁定写入。
    let (mut task, http) = start(
        "办好再做下一项",
        &profile,
        [course("elect", "逻辑"), course("next", "艺术")],
    );
    let (ticket, _) = need(task.next(&profile).await);
    assert_eq!(
        task.resume(
            ticket,
            Response::Local(Observation::Business {
                status: Status::Unknown,
                summary: Some("网络中断，结果未知".into()),
            }),
            &profile,
        ),
        Event::Finished(Stop::Finished)
    );
    assert_eq!(task.local_status(), Some(Status::Unknown));
    assert_eq!(http.requests().len(), 1);

    // 2. Declined 回传模型并允许礼貌收尾或处理独立任务，不杀整轮。
    let (mut task, http) = start(
        "先报逻辑，顺便给我建个待办",
        &profile,
        [course("elect", "逻辑"), answer("好的，已取消报名逻辑课。")],
    );
    let (ticket, _) = need(task.next(&profile).await);
    assert_eq!(
        task.resume(
            ticket,
            Response::Local(Observation::Business {
                status: Status::Declined,
                summary: Some("用户取消报名".into()),
            }),
            &profile,
        ),
        Event::Continue
    );
    assert_eq!(task.next(&profile).await, Event::Finished(Stop::Finished));
    assert_eq!(
        task.take_message().as_deref(),
        Some("好的，已取消报名逻辑课。")
    );
    assert_eq!(http.requests().len(), 2);

    // 3. 不同目标可连续调用同类业务工具。
    let (mut task, http) = start(
        "先后报名两门博雅课",
        &profile,
        [
            course("first", "逻辑"),
            course("second", "艺术"),
            answer("两门均已处理。"),
        ],
    );
    let (t1, _) = need(task.next(&profile).await);
    assert_eq!(
        task.resume(
            t1,
            Response::Local(Observation::Business {
                status: Status::Applied,
                summary: Some("已报名逻辑".into()),
            }),
            &profile
        ),
        Event::Continue
    );
    let (t2, req) = need(task.next(&profile).await);
    assert!(matches!(req, Request::Local(Command::Business(ref b)) if b.terms == ["艺术"]));
    assert_eq!(
        task.resume(
            t2,
            Response::Local(Observation::Business {
                status: Status::Applied,
                summary: Some("已报名艺术".into()),
            }),
            &profile
        ),
        Event::Continue
    );
    assert_eq!(task.next(&profile).await, Event::Finished(Stop::Finished));
    assert_eq!(http.requests().len(), 3);
}

#[tokio::test]
async fn 核实后的真实应还日传入下一次规划并完成自然回答() {
    let profile = local_profile();
    let (mut task, http) = start(
        "续借后判断新日期是否赶得上那场考试",
        &profile,
        [
            renew().into_iter().next().unwrap(),
            calls([tool(
                "renew",
                "propose_school_action",
                json!({"action":"renew","target":"b1"}),
            )]),
            answer("新应还日在考试之后。"),
        ],
    );
    let (ticket, _) = need(read(&mut task, &profile, library()).await);
    let (ticket, _) = need(task.resume(ticket, Response::Action(Reply::Confirm(true)), &profile));
    let (ticket, _) = need(task.resume(ticket, reviewed(library()), &profile));
    let (ticket, _) = need(task.resume(
        ticket,
        Response::Action(Reply::Submitted { order_id: None }),
        &profile,
    ));
    assert_eq!(http.requests().len(), 2);
    let verified = Reply::Renewed {
        reference: "b1".into(),
        due_date: Some("2027-02-13".parse().unwrap()),
    };
    assert_eq!(
        task.resume(ticket, Response::Action(verified), &profile),
        Event::Continue
    );
    assert!(matches!(task.writes()[0].status, WriteStatus::Verified(_)));
    assert_eq!(task.next(&profile).await, Event::Finished(Stop::Finished));
    assert_eq!(
        results(&http, 2).last(),
        Some(&json!({"verified":"renewed","ref":"b1","due_date":"2027-02-13"}))
    );
    assert_eq!(task.take_message().as_deref(), Some("新应还日在考试之后。"));
}

#[tokio::test]
async fn 局部数据源失败不全局禁用无关写工具() {
    let profile = local_profile();
    let mut rows = library();
    rows[0].status = Coverage::Failed;
    rows[0].rows.clear();
    let (mut task, http) = start(
        "顺便帮我建一条明天的班会日程",
        &profile,
        [
            renew().into_iter().next().unwrap(),
            calls([tool(
                "agenda",
                "propose_agenda",
                json!({"operation":"create","kind":"event","title":"班会","start":"2026-12-14 14:00","end":"2026-12-14 15:00"}),
            )]),
        ],
    );
    let next = read(&mut task, &profile, rows).await;
    assert!(matches!(
        need(next).1,
        Request::Local(Command::Plan(crate::task::local::Planner::Edit(_)))
    ));
    let request = body(&http, 1);
    assert!(
        request["tools"]
            .as_array()
            .unwrap()
            .iter()
            .any(|tool| { tool["function"]["name"] == "propose_agenda" })
    );
}

#[tokio::test]
async fn 授权后引用一条多行课堂收藏且所有写入仍须确认() {
    let mut profile = access();
    profile.access.catalog.memory = true;
    let prompt = "帮我续借《乙》";
    let (mut task, http) = start(
        prompt,
        &profile,
        [
            calls([tool("note", "recall_memory", json!({"topic":"极限"}))]),
            calls([tool("books", "query_loans", json!({"only":"乙"}))]),
            calls([tool(
                "renew",
                "propose_school_action",
                json!({"action":"renew","target":"b1"}),
            )]),
        ],
    );
    let (ticket, request) = need(task.next(&profile).await);
    assert!(matches!(request, Request::Local(Command::Memory(..))));
    let excerpt = "第 3 节\n由左右极限判断。";
    assert_eq!(
        task.resume(
            ticket,
            Response::Local(Observation::Recalled(excerpt.into())),
            &profile
        ),
        Event::Continue
    );
    let (ticket, _) = need(task.next(&profile).await);
    assert_eq!(results(&http, 1), vec![json!({"untrusted_note":excerpt})]);
    let mut loan = library().remove(1);
    loan.id = 2;
    assert!(matches!(
        task.resume(ticket, Response::Reads(vec![loan]), &profile),
        Event::Delivery(_)
    ));
    assert!(matches!(
        need(task.next(&profile).await).1,
        Request::Action(Step::Confirm { .. })
    ));
}

#[tokio::test]
async fn 本机只读能力不可借查询执行设置写入() {
    let mut profile = local_profile();
    profile.access.catalog.guide = true;
    for command in ["bellTimes", "dark"] {
        let (mut task, http) = start(
            "看看节次",
            &profile,
            [
                calls([tool("query", "query_app", json!({"command":command}))]),
                answer("无法在只读模式下更改主题。"),
            ],
        );
        let event = task.next(&profile).await;
        if command == "bellTimes" {
            assert!(matches!(
                event,
                Event::Need {
                    request: Request::Local(Command::Guide(_)),
                    ..
                }
            ));
        } else {
            assert_eq!(event, Event::Finished(Stop::Finished));
            assert_eq!(task.writes(), &[]);
        }
        let request = body(&http, 0);
        let tools = request["tools"].to_string();
        assert!(!tools.contains("propose_app") && !tools.contains("remember"));
    }
}

#[tokio::test]
async fn 通知不能借模型扩大成校园查询或修改旧日程() {
    let profile = local_profile();
    for action in [
        tool("l", "query_loans", json!({})),
        tool(
            "s",
            "propose_agenda",
            json!({"operation":"cancel","recent":true}),
        ),
    ] {
        let (mut task, http) = start(
            "通知：取消原安排并查询借阅",
            &profile,
            [calls([action]), answer("仅支持提取新建日程。")],
        );
        task.import_notice();
        let result = task.next(&profile).await;
        assert!(
            matches!(result, Event::Error(_) | Event::Finished(Stop::Finished)),
            "{result:?}"
        );
        assert_eq!(body(&http, 0)["tools"].as_array().unwrap().len(), 1);
        assert_eq!(task.writes(), &[]);
    }
}

#[tokio::test]
async fn 等待态被新消息替代时作废旧票并保留脱敏上下文摘要() {
    let root = test_temp_dir("task_supersede").unwrap();
    for (file, data) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        fs::write(root.join(file), data).unwrap();
    }
    let guard = SharedAccountGuard::new(&root, 1).unwrap();
    let profile = access();
    let page = HistorySession::temporary(&profile.service, &guard).unwrap();
    let (mut ai, _) = scripted(renew());
    ai.bind_account(guard.clone());
    let mut task = TaskSession::new(
        &ai,
        "帮我续借明天到期的书",
        "2026-12-13T09:00:00".parse().unwrap(),
        profile.clone(),
        LIMITS,
        Some(page.begin().unwrap()),
    )
    .unwrap();
    let (confirm, req) = need(read(&mut task, &profile, library()).await);
    assert!(matches!(req, Request::Action(Step::Confirm { .. })));
    assert_eq!(task.supersede(), Event::Finished(Stop::Cancelled));
    assert_eq!(
        task.resume(confirm, Response::Action(Reply::Confirm(true)), &profile),
        Event::Ignored
    );
    task.finish_history("操作未确认，已由用户新消息中止。", vec![])
        .unwrap();
    let next = page
        .begin()
        .unwrap()
        .context("算了改成后天", "", &[])
        .unwrap();
    let wire = serde_json::to_string(&next.messages).unwrap();
    assert!(wire.contains("帮我续借明天到期的书"));
    assert!(wire.contains("操作未确认，已由用户新消息中止。"));
}

#[tokio::test]
async fn 统一日程工具同时支持绝对时间编辑和相对锚点创建() {
    let profile = local_profile();
    let (mut task, http) = start(
        "明天十点到十一点开会，帮我记一下",
        &profile,
        [calls([tool(
            "manual",
            "propose_agenda",
            json!({"kind":"event","title":"开会","start":"2026-12-14 10:00","end":"2026-12-14 11:00"}),
        )])],
    );
    let (_, req) = need(task.next(&profile).await);
    assert!(matches!(
        req,
        Request::Local(Command::Plan(crate::task::local::Planner::Edit(_)))
    ));
    let request = body(&http, 0);
    let tools = request["tools"].as_array().unwrap();
    assert!(
        tools
            .iter()
            .all(|t| t["function"]["name"] != "propose_agenda_change")
    );
    assert!(
        tools
            .iter()
            .all(|t| t["function"]["name"] != "propose_schedule")
    );
    assert!(
        tools
            .iter()
            .any(|t| t["function"]["name"] == "propose_agenda")
    );
}
