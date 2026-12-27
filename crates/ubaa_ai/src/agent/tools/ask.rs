use super::{invalid, parse, plan};
use crate::agent::{
    protocol::{Status, ToolError, ToolOutput, ToolProjection},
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
            "单独询问缺少的关键条件，提供 1 至 3 个选项。卡片自带输入框，options 省略「其他/请填写」。不能替代写操作确认。",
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
