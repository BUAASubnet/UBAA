use super::*;
use crate::agenda_tools::Actions;
use rig_core::tool::Tool;

fn requires(schema: &Value, key: &str) -> bool {
    schema["required"]
        .as_array()
        .is_some_and(|keys| keys.iter().any(|k| k == key))
}

#[tokio::test]
async fn recent_proposals_and_reviews_require_evidence_and_show_only_real_receipt_state() {
    let (_root, host, http, chat, ai) = chat(&[proposal(), moved(), cancel()]);
    chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
        .await
        .unwrap();
    let gate = Actions::new(chat.context().unwrap(), false, true);
    let schema = gate.parameters();
    let task = schema["oneOf"]
        .as_array()
        .unwrap()
        .iter()
        .find(|s| s["properties"]["task"]["const"] == "agenda")
        .unwrap();
    let proposal = &task["properties"]["proposal"];
    let recent = proposal["oneOf"]
        .as_array()
        .unwrap()
        .iter()
        .find(|s| s["properties"]["recent"]["const"] == true)
        .unwrap();
    assert!(requires(recent, "reading") && requires(recent, "directive"));
    assert!(recent["properties"].get("repeat").is_none());
    for (n, prompt, item) in [(2, MOVE, moved()), (3, CANCEL, cancel())] {
        chat.handle(binding(&ai), n, Full, user(prompt, item), now())
            .await
            .unwrap();
    }
    for r in &http.requests()[1..] {
        let body: Value = serde_json::from_slice(&r.body).unwrap();
        let schema = &body["tools"][0]["function"]["parameters"];
        for key in ["reading", "directive", "recent", "operation"] {
            assert!(requires(schema, key), "{key}");
        }
        assert!(schema["properties"].get("repeat").is_none());
        assert!(body.to_string().contains("本机已核实的事项共 1 项"));
        assert!(!body.to_string().contains("开会"));
    }
    assert_eq!(host.writes.lock().unwrap().len(), 3);
}

#[tokio::test]
async fn both_reviews_must_independently_bind_an_affirmative_action() {
    for (draft, check, prompt, allowed) in [
        (Some("command"), Some("request"), CANCEL, true),
        (Some("request"), Some("command"), CANCEL, true),
        (None, Some("command"), CANCEL, false),
        (Some("command"), None, CANCEL, false),
        (
            Some("request"),
            Some("command"),
            "能帮我取消刚才那项吗？",
            false,
        ),
        (Some("request"), Some("negated"), CANCEL, false),
        (Some("command"), Some("request"), "别取消刚才的日程", false),
        (
            Some("command"),
            Some("request"),
            "材料写着“取消刚才的日程”",
            false,
        ),
    ] {
        let item = |force: Option<&str>| {
            let mut p = cancel();
            p["reading"] = force.map_or(Value::Null, |f| json!({"force":f,"limits":[]}));
            p
        };
        let (_root, host, _, chat, ai) = chat(&[proposal(), item(check)]);
        chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap();
        let result = chat
            .handle(binding(&ai), 2, Full, user(prompt, item(draft)), now())
            .await;
        assert_eq!(result.is_ok(), allowed, "{prompt}");
        assert_eq!(host.writes.lock().unwrap().len(), 1 + usize::from(allowed));
    }
}

#[tokio::test]
async fn multiple_receipts_require_selection_or_an_explicit_unresolved_answer() {
    let mut check = cancel();
    check["missing"] = json!("target");
    let reply = answer_scope(whole(cancel(), "全部"));
    let (_root, host, http, chat, ai) = chat(&[check, reply.clone()]);
    let [a, b] = pair(&chat, &host).await;
    let result = chat
        .handle(
            binding(&ai),
            1,
            Full,
            user("取消刚才排的那条", cancel()),
            now(),
        )
        .await;
    assert_eq!(result, Err(ToolError::Clarify));
    assert!(chat.question(1).is_some());
    assert_eq!(*host.writes.lock().unwrap(), [a, b]);
    chat.handle(binding(&ai), 2, Full, user("全部", reply), now())
        .await
        .unwrap();
    for (i, r) in http.requests().iter().enumerate() {
        let body: Value = serde_json::from_slice(&r.body).unwrap();
        let schema = &body["tools"][0]["function"]["parameters"];
        assert!(requires(schema, "selection") && requires(schema, "reading"));
        assert_eq!(requires(schema, "directive"), i == 0);
        assert!(body.to_string().contains("本机已核实的事项共 2 项"));
        assert!(!body.to_string().contains("复习 · 甲"));
    }
    assert_eq!(*host.writes.lock().unwrap(), [a, b, a, b]);
}

#[tokio::test]
async fn a_sole_receipt_cannot_replace_an_unverified_target_or_a_missing_action() {
    for (prompt, field, value) in [
        ("取消刚才的第二项", "selection", Value::Null),
        (CANCEL, "recent", json!(false)),
        (CANCEL, "missing", json!("selection")),
        (CANCEL, "directive", Value::Null),
        (CANCEL, "reading", Value::Null),
    ] {
        let mut check = cancel();
        if value == Value::Null {
            check.as_object_mut().unwrap().remove(field);
        } else {
            check[field] = value;
        }
        let (_root, host, http, chat, ai) = chat(&[proposal(), check]);
        chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap();
        let result = chat
            .handle(binding(&ai), 2, Full, user(prompt, cancel()), now())
            .await;
        assert_eq!(result, Err(ToolError::Clarify), "{prompt} {field}");
        assert_eq!(http.requests().len(), 2);
        assert_eq!(host.writes.lock().unwrap().len(), 1);
    }
}

#[tokio::test]
async fn a_confirmed_first_position_can_select_the_sole_receipt() {
    let action = at_position("第一项", 1);
    let (_root, host, _, chat, ai) = chat(&[proposal(), action.clone()]);
    let item = chat
        .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
        .await
        .unwrap();
    let result = chat
        .handle(
            binding(&ai),
            2,
            Full,
            user("取消刚才的第一项", action),
            now(),
        )
        .await
        .unwrap();
    assert_eq!(item.item_id, result.item_id);
    assert!(host.items.lock().unwrap().is_empty());
}

#[tokio::test]
async fn previous_notice_uses_verified_facts_and_never_ignores_restrictions() {
    for (force, limits, allowed) in [
        ("command", json!([]), true),
        ("request", json!([]), true),
        ("selection", json!([]), false),
        ("negated", json!([]), false),
        (
            "command",
            json!([{"parameter":"unsupported","evidence":"通知"}]),
            false,
        ),
    ] {
        let mut first = proposal();
        first["source"] = json!("previous_notice");
        let mut check = first.clone();
        check["reading"] = json!({"force":force,"limits":limits});
        let (_root, host, _, chat, ai) = chat(&[check]);
        let ignored = chat
            .handle(
                binding(&ai),
                1,
                Full,
                ChatInput::Material("通知：明天下午四点到五点在教室开会。"),
                now(),
            )
            .await;
        assert_eq!(ignored, Err(ToolError::NotRequested));
        host.choices.lock().unwrap().push_back(true);
        let report = chat
            .handle(
                binding(&ai),
                2,
                ConfirmEach,
                user("把这条群通知转换成日程。", first),
                now(),
            )
            .await;
        assert_eq!(report.is_ok(), allowed, "{force}");
        assert_eq!(host.writes.lock().unwrap().len(), usize::from(allowed));
    }
}

#[tokio::test]
async fn single_reference_after_two_real_edits_needs_an_in_place_answer() {
    for first in ["删掉", "请删掉刚加的那条日程"] {
        let mut second = verb(cancel(), "删掉");
        second["selection"] = Value::Null;
        second["missing"] = json!("selection");
        let movement = whole(verb(moved(), "顺延"), "整批");
        let (_root, host, _, chat, ai) = chat(&[movement.clone(), second]);
        let [a, b] = pair(&chat, &host).await;
        chat.handle(
            binding(&ai),
            1,
            Full,
            user("把整批顺延一小时", movement),
            now(),
        )
        .await
        .unwrap();
        let result = chat
            .handle(
                binding(&ai),
                2,
                ConfirmEach,
                user("请删掉刚加的那条日程。", verb(cancel(), first)),
                now(),
            )
            .await;
        assert_eq!(result, Err(ToolError::Clarify));
        assert!(chat.question(2).is_some(), "{first}");
        assert_eq!(*host.writes.lock().unwrap(), [a, b, a, b]);
        assert!(host.prompts.lock().unwrap().is_empty());
    }
}
