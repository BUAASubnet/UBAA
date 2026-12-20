use super::{invalid, parse, plan};
use crate::agent::{
    protocol::{ErrorCode, Status, ToolError, ToolOutput, ToolProjection},
    runtime::{
        CallPlan, InteractiveInput, InteractiveRequest, Invocation, ToolFuture, ToolHandler,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};

pub(super) struct AskUser;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Args {
    question: String,
    options: Vec<String>,
    allow_custom: Option<bool>,
}

impl ToolHandler for AskUser {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "ask_user".try_into().unwrap(),
            "向用户提出一个简短澄清问题，并提供 1 到 3 个选项及可选自定义输入，供用户在卡片上点选。卡片自带自定义输入框，不要把「其他/请填写」写入 options。仅在缺少关键条件时使用，不得替代写操作确认。",
            json!({"type":"object","additionalProperties":false,"required":["question","options"],"properties":{
                "question":{"type":"string","minLength":1,"maxLength":200},
                "options":{"type":"array","minItems":1,"maxItems":3,"uniqueItems":true,"items":{"type":"string","minLength":1,"maxLength":40}},
                "allow_custom":{"type":"boolean","default":true}
            }}),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: Args = parse(&args)?;
        let question = input.question.trim();
        let options: Vec<_> = input.options.iter().map(|option| option.trim()).collect();
        if !(1..=200).contains(&question.chars().count())
            || !(1..=3).contains(&options.len())
            || options.iter().enumerate().any(|(index, option)| {
                !(1..=40).contains(&option.chars().count()) || options[..index].contains(option)
            })
        {
            return Err(invalid());
        }
        Ok(plan(
            json!({"question":question,"options":options,"allow_custom":input.allow_custom.unwrap_or(true)}),
            vec![],
            "请补充信息",
        ))
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let input: Args = parse(&call.arguments)?;
            let allow_custom = input.allow_custom.unwrap_or(true);
            let request = InteractiveRequest::Question {
                question: input.question,
                options: input.options.clone(),
                allow_custom,
            };
            match call.context.interactive(request).await? {
                None => ToolProjection::new(ToolOutput::new(Status::Declined)),
                Some(InteractiveInput::Answer(answer)) => {
                    let text = answer.trim();
                    if text.is_empty()
                        || (!allow_custom && !input.options.iter().any(|option| option == text))
                    {
                        return Err(invalid());
                    }
                    crate::privacy::check(text).map_err(|_| {
                        ToolError::new(ErrorCode::InvalidArgs, "回答包含敏感信息，未发送")
                    })?;
                    ToolProjection::new(ToolOutput::ok(json!({"answer":text})))
                }
                Some(
                    InteractiveInput::Exercise(_)
                    | InteractiveInput::Booking(_)
                    | InteractiveInput::Scan(_),
                ) => Err(ToolError::stale()),
            }
        })
    }
}
