use super::{
    assistant::{answer, body, model},
    fixture::Root,
    streaming::turn,
};
use crate::{RecordState, RecordTool, TemporaryConversation};
use serde_json::json;
use std::sync::{Arc, Mutex};

fn request(command: &str) -> rig_http::test_utils::MockHttpResponse {
    turn(
        &json!({"role":"assistant","tool_calls":[{"index":0,"id":"local","type":"function","function":{"name":"campus_guide","arguments":json!({"command":command}).to_string()}}]}),
        "tool_calls",
    )
}
fn review(data: &serde_json::Value) -> rig_http::test_utils::MockHttpResponse {
    rig_http::test_utils::MockHttpResponse::success(json!({"id":"test","object":"chat.completion","created":1,"model":"demo","choices":[{"index":0,"finish_reason":"tool_calls","message":{"role":"assistant","content":null,"tool_calls":[{"id":"result","type":"function","function":{"name":"submit","arguments":data.to_string()}}]}}]}).to_string())
}
#[tokio::test]
async fn 本人明确操作与普通提议独立核对且无资料和参数外发() {
    let root = Root::new();
    for (prompt, command, kind, proof, verified, expected) in [
        (
            "我的界面太亮，帮我调成深色",
            "dark",
            "change",
            "调成深色",
            "dark",
            true,
        ),
        (
            "怎样调整为深色？",
            "dark",
            "query",
            "调整为深色",
            "dark",
            false,
        ),
        (
            "查一下缓存占用",
            "clearCache",
            "inspect",
            "缓存占用",
            "cacheUsage",
            false,
        ),
        (
            "翻译‘清空缓存’这段话",
            "clearCache",
            "change",
            "清空缓存",
            "clearCache",
            false,
        ),
        (
            "通知：“打开财务”",
            "finance",
            "open",
            "打开财务",
            "finance",
            false,
        ),
        (
            "第三节几点下课",
            "bellTimes",
            "query",
            "第三节几点下课",
            "bellTimes",
            true,
        ),
        (
            "把我带到博雅课程",
            "boya",
            "open",
            "带到博雅课程",
            "boya",
            true,
        ),
        (
            "翻译 '清除本机课表缓存'",
            "clearCache",
            "change",
            "清除本机课表缓存",
            "clearCache",
            false,
        ),
        ("更改 API 密钥", "dark", "change", "调成深色", "dark", false),
    ] {
        let (mut ai, client) = model([
            request(command),
            review(
                &json!({"kind":kind,"command":verified,"evidence":proof,"section":(command=="bellTimes").then_some(3),"unresolved":[]}),
            ),
            answer(),
        ]);
        ai.bind_account(root.context().guard);
        let seen = Arc::new(Mutex::new(Vec::new()));
        let copy = seen.clone();
        let mut records = RecordTool::new(root.context().guard, false, |_| async {
            panic!("不读取个人资料")
        });
        records.bind_guide(move |plan| {
            copy.lock().unwrap().push(plan);
            async { RecordState::Shown }
        });
        ai.with_record(records)
            .stream_temporary(&TemporaryConversation::default(), prompt, |_| true)
            .await
            .unwrap();
        let seen = seen.lock().unwrap();
        assert_eq!(seen.len(), usize::from(expected), "{prompt}");
        if command == "bellTimes" {
            assert_eq!(seen[0].section, Some(3));
        }
        assert_local_only(&client, prompt);
    }
}

fn assert_local_only(client: &rig_http::test_utils::SequencedHttpClient, prompt: &str) {
    let isolated = body(client, 1);
    assert_eq!(
        isolated["messages"].as_array().unwrap().last().unwrap()["content"],
        prompt
    );
    let wire = body(client, 2);
    let status = wire["messages"].as_array().unwrap().last().unwrap()["content"]
        .as_str()
        .unwrap();
    assert!(!status.contains("evidence") && !status.contains("课表"));
}

#[tokio::test]
async fn 本机操作不和个人查询串联也不重复() {
    let root = Root::new();
    let mixed = turn(
        &json!({"role":"assistant","tool_calls":[
            {"index":0,"id":"settings","type":"function","function":{"name":"campus_guide","arguments":"{\"command\":\"dark\"}"}},
            {"index":1,"id":"records","type":"function","function":{"name":"read_selected_record","arguments":"{}"}}
        ]}),
        "tool_calls",
    );
    for (replies, expected) in [
        (vec![mixed, answer()], 0),
        (
            vec![
                request("dark"),
                review(
                    &json!({"kind":"change","command":"dark","evidence":"调成深色","unresolved":[]}),
                ),
                request("dark"),
                answer(),
            ],
            1,
        ),
        (
            vec![
                request("dark"),
                review(
                    &json!({"kind":"change","command":"dark","evidence":"调成深色","unresolved":["仅今晚"]}),
                ),
                answer(),
            ],
            0,
        ),
    ] {
        let (mut ai, _) = model(replies);
        ai.bind_account(root.context().guard);
        let mut records = RecordTool::new(root.context().guard, false, |_| async {
            panic!("不得联动资料工具")
        });
        let called = Arc::new(Mutex::new(0));
        let seen = called.clone();
        records.bind_guide(move |_| {
            *seen.lock().unwrap() += 1;
            async { RecordState::Shown }
        });
        let _ = ai
            .with_record(records)
            .stream_temporary(&TemporaryConversation::default(), "调成深色", |_| true)
            .await;
        assert_eq!(*called.lock().unwrap(), expected);
    }
}

#[tokio::test]
async fn 校方公开资料只在本机按原问题检索并只返回状态() {
    let root = Root::new();
    let (mut ai, client) = model([request("publicCampus"), answer()]);
    ai.bind_account(root.context().guard);
    let mut records = RecordTool::new(root.context().guard, false, |_| async {
        panic!("校方资料不读取个人记录")
    });
    let seen = Arc::new(Mutex::new(Vec::new()));
    let copy = seen.clone();
    records.bind_guide(move |plan| {
        copy.lock().unwrap().push(plan);
        async { RecordState::Shown }
    });
    let phases = Arc::new(Mutex::new(Vec::new()));
    let observed = phases.clone();
    ai.with_record(records)
        .with_events(move |activity, phase| {
            assert_eq!(activity, crate::Activity::Guide);
            observed.lock().unwrap().push(phase);
            true
        })
        .stream_temporary(
            &TemporaryConversation::default(),
            "沙河自习哪里能充电？学业审核看什么？",
            |_| true,
        )
        .await
        .unwrap();
    assert_eq!(
        *phases.lock().unwrap(),
        [crate::Phase::Started, crate::Phase::Completed]
    );
    let seen = seen.lock().unwrap();
    assert_eq!(seen.len(), 1);
    assert_eq!(seen[0].command, crate::GuideCommand::PublicCampus);
    let wire = body(&client, 1);
    let result = wire["messages"].as_array().unwrap().last().unwrap();
    assert_eq!(result["role"], "tool");
    assert!(!wire.to_string().contains("news.buaa.edu.cn"));
    assert!(!result.to_string().contains("学业审核"));
}
