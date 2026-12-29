use rig_core::message::{Message, ToolResultContent, UserContent};
use serde_json::{Value, json};

fn references(value: &Value, retained: &mut Vec<Value>) {
    match value {
        Value::Object(fields) => {
            for (name, item) in fields {
                if name == "ref" || name.ends_with("_ref") || name == "id" || name.ends_with("_id")
                {
                    retained.push(json!({(name):item}));
                } else {
                    references(item, retained);
                }
            }
        }
        Value::Array(items) => {
            for item in items {
                references(item, retained);
            }
        }
        _ => (),
    }
}

fn fold(message: &mut Message) -> bool {
    let mut shrunk = false;
    let Message::User { content } = message else {
        return false;
    };
    for part in content {
        let UserContent::ToolResult(result) = part else {
            continue;
        };
        for block in &mut result.content {
            if matches!(block, ToolResultContent::Image(_)) {
                *block = ToolResultContent::text("[上下文过长，已省略幻灯片图片]");
                shrunk = true;
                continue;
            }
            let ToolResultContent::Text(text) = block else {
                continue;
            };
            if text.text.len() < 512 {
                continue;
            }
            let Ok(mut output) = serde_json::from_str::<Value>(&text.text) else {
                continue;
            };
            let mut ids = Vec::new();
            references(&output["data"], &mut ids);
            output["data"] =
                json!({"references":ids,"truncated":true,"note":"上下文过长，已省略工具正文"});
            let compact = output.to_string();
            if compact.len() < text.text.len() {
                text.text = compact;
                shrunk = true;
            }
        }
    }
    shrunk
}

pub(super) fn compact_for_retry(history: &mut Vec<Message>, prior: &mut usize) -> bool {
    let end = history.len().saturating_sub(2);
    let mut shrunk = false;
    for message in history.iter_mut().take(end).skip(*prior + 1) {
        shrunk |= fold(message);
    }
    if shrunk {
        return true;
    }
    if *prior >= 2 {
        history.drain(0..2);
        *prior -= 2;
        return true;
    }
    history.last_mut().is_some_and(fold)
}

#[cfg(test)]
mod tests {
    use super::*;
    use rig_core::message::{AssistantContent, CallId};

    #[test]
    fn folds_earlier_results_then_evicts_pairs_before_folding_latest() {
        let call = |id: &str| {
            Message::from(AssistantContent::tool_call(
                id.to_owned(),
                "read".try_into().unwrap(),
                json!({}),
            ))
        };
        let result = |id: &str, body: &str| {
            Message::tool_result(
                CallId::from_wire(id),
                "read".try_into().unwrap(),
                json!({"status":"ok","data":{"items":[{"ref":"item_1","body":body}]}}).to_string(),
            )
        };
        let latest = result("latest", &"新正文".repeat(200));
        let mut history = vec![
            Message::user("旧问题"),
            Message::assistant("旧回答"),
            Message::user("本轮目标"),
            call("old"),
            result("old", &"正文".repeat(200)),
            call("latest"),
            latest.clone(),
        ];
        let mut prior = 2;
        assert!(compact_for_retry(&mut history, &mut prior));
        assert_eq!(prior, 2);
        let folded = serde_json::to_string(&history[4]).unwrap();
        for field in ["item_1", "status", "truncated", "old"] {
            assert!(folded.contains(field));
        }
        assert!(!folded.contains("正文正文"));
        assert!(compact_for_retry(&mut history, &mut prior));
        assert_eq!(prior, 0);
        assert_eq!(history[0], Message::user("本轮目标"));
        assert_eq!(history[4], latest);
        assert!(compact_for_retry(&mut history, &mut prior));
        assert_ne!(history[4], latest);
        assert!(!compact_for_retry(&mut history, &mut prior));
    }

    #[test]
    fn 先折叠较早的幻灯片再移除历史问答最后折叠最新图片() {
        let result = |id: &str| {
            Message::from(vec![UserContent::tool_result(
                CallId::from_wire(id),
                "recording_read".try_into().unwrap(),
                vec![
                    ToolResultContent::text("选页"),
                    ToolResultContent::Image(rig_core::message::Image::default()),
                ],
            )])
        };
        let latest = result("latest");
        let mut history = vec![
            Message::user("旧问题"),
            Message::assistant("旧回答"),
            Message::user("看图"),
            Message::assistant("第一页"),
            result("old"),
            Message::assistant("第二页"),
            latest.clone(),
        ];
        let mut prior = 2;
        assert!(compact_for_retry(&mut history, &mut prior));
        assert_eq!(prior, 2);
        assert_eq!(
            history[4].results().next().unwrap().content,
            [
                ToolResultContent::text("选页"),
                ToolResultContent::text("[上下文过长，已省略幻灯片图片]")
            ]
        );
        assert_eq!(history[6], latest);
        assert!(compact_for_retry(&mut history, &mut prior));
        assert_eq!(prior, 0);
        assert_eq!(history[4], latest);
        assert!(compact_for_retry(&mut history, &mut prior));
        assert_ne!(history[4], latest);
        assert!(!compact_for_retry(&mut history, &mut prior));
    }
}
