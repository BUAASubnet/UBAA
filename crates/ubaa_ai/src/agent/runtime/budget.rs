use crate::AiError;
use rig_core::{
    completion::CompletionRequest,
    message::{Message, ToolResultContent, UserContent},
};
use serde_json::{Value, json};
use std::sync::Arc;

fn estimate(value: &impl serde::Serialize) -> Result<usize, AiError> {
    let text = serde_json::to_string(value).map_err(|_| AiError::InvalidResponse)?;
    let ascii = text.bytes().filter(u8::is_ascii).count();
    let non_ascii = text.chars().count() - ascii;
    Ok(16 + ascii.div_ceil(4) + (non_ascii * 3).div_ceil(2))
}

fn message_cost(message: &Message) -> Result<usize, AiError> {
    if let Message::User { content } = message {
        if !content
            .iter()
            .any(|part| matches!(part, UserContent::Image(_)))
        {
            return estimate(message);
        }
        let mut cost = 32;
        for part in content {
            cost += match part {
                UserContent::Image(_) => 4096,
                other => estimate(other)?,
            };
        }
        return Ok(cost);
    }
    estimate(message)
}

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

fn fold(message: &mut Message) {
    let Message::User { content } = message else {
        return;
    };
    for part in content {
        let UserContent::ToolResult(result) = part else {
            continue;
        };
        for block in &mut result.content {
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
            output["data"] = json!({"references":ids,"truncated":true,"note":"较早的工具正文已按上下文预算省略"});
            let compact = output.to_string();
            if compact.len() < text.text.len() {
                text.text = compact;
            }
        }
    }
}

pub(super) fn input_budget(output_limit: Option<u64>) -> Result<usize, AiError> {
    let reserve =
        usize::try_from(output_limit.unwrap_or(4096)).map_err(|_| AiError::ContextLimit)?;
    65_536_usize
        .checked_sub(reserve)
        .ok_or(AiError::ContextLimit)
}

pub(super) fn fit(
    request: &mut CompletionRequest,
    prior: usize,
    available: usize,
) -> Result<(), AiError> {
    let history = &mut request.chat_history;
    let mut cost = estimate(&request.tools)? + 128;
    for message in history.iter() {
        cost += message_cost(message)?;
    }
    let end = history.len().saturating_sub(2);
    for index in (prior + 3..end).step_by(2) {
        if cost <= available {
            return Ok(());
        }
        let result = &mut history[index];
        cost -= message_cost(result)?;
        fold(Arc::make_mut(result));
        cost += message_cost(result)?;
    }
    for start in (0..prior / 2)
        .map(|_| 1)
        .chain((0..history.len().saturating_sub(prior + 4) / 2).map(|_| 2))
    {
        if cost <= available {
            return Ok(());
        }
        for message in history.drain(start..start + 2) {
            cost -= message_cost(&message)?;
        }
    }
    if cost > available {
        return Err(AiError::ContextLimit);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use rig_core::message::{AssistantContent, CallId};

    #[test]
    fn chinese_and_mixed_text_charge_the_system_message_once() {
        let chinese = "课".repeat(3000);
        assert_eq!(estimate(&chinese).unwrap(), 16 + 1 + 4500);
        assert_eq!(estimate(&"课程ABCD").unwrap(), 16 + 2 + 3);
        let mut request = CompletionRequest::new("查询").preamble(chinese);
        let limit = 128
            + estimate(&request.tools).unwrap()
            + message_cost(&request.chat_history[1]).unwrap()
            + message_cost(&request.chat_history[0]).unwrap();
        fit(&mut request, 0, limit).unwrap();
        assert_eq!(fit(&mut request, 0, limit - 1), Err(AiError::ContextLimit));
    }

    #[test]
    fn charges_per_image_without_counting_base64_as_text() {
        let mut jpeg = vec![0xff; 128 * 1024];
        jpeg[1] = 0xd8;
        let make = |count| {
            CompletionRequest::new(
                super::super::images::message("说明".into(), &vec![jpeg.clone(); count]).unwrap(),
            )
        };
        fit(&mut make(1), 0, 5000).unwrap();
        assert_eq!(fit(&mut make(2), 0, 5000), Err(AiError::ContextLimit));
    }

    #[test]
    fn folds_before_evicting_pairs_and_keeps_receipts_and_last_group() {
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
        let mut request = CompletionRequest::new(result("latest", "完整结果"))
            .messages([
                Message::user("旧".repeat(1000)),
                Message::assistant("旧回答"),
                Message::user("本轮目标"),
                call("old"),
                result("old", &"正文".repeat(1500)),
                call("latest"),
            ])
            .preamble("固定规则");
        let original = request.chat_history.clone();
        fit(&mut request, 2, 8000).unwrap();
        assert_eq!(request.chat_history, original);
        fit(&mut request, 2, 6000).unwrap();
        assert_eq!(request.chat_history.len(), 8);
        let folded = serde_json::to_string(&request.chat_history[5]).unwrap();
        for field in ["item_1", "status", "truncated", "old"] {
            assert!(folded.contains(field));
        }
        assert!(!folded.contains("正文正文"));
        fit(&mut request, 2, 1300).unwrap();
        assert_eq!(request.chat_history.len(), 6);
        assert_eq!(request.chat_history[0], original[0]);
        assert_eq!(request.chat_history[1], original[3]);
        assert_eq!(&request.chat_history[4..], &original[6..]);
        assert_eq!(fit(&mut request, 0, 100), Err(AiError::ContextLimit));
    }
}
