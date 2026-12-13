//! 分类与提取使用中文业务规则，仍由 Rig 生成参数结构并检查字段。
use super::ProviderIssue;
use crate::AiError;
use rig_agent::{
    agent::{AgentHook, HookContext, OutcomeAction, OutcomeEvent, TypedRun},
    completion::StructuredOutputError,
    extractor::ExtractorBuilder,
};
use rig_core::{DynModel, ErrorKind, ErrorReport, operation::Completion};

// Rig 也接受普通文本中的完整 JSON。放宽上游的工具选择后，本机仍只接收一次真实的 submit 调用。
struct RequireSubmit;

impl AgentHook for RequireSubmit {
    fn on_outcome(
        &self,
        _: &HookContext,
        event: OutcomeEvent<'_>,
    ) -> impl Future<Output = OutcomeAction> {
        let invalid = event.completion().is_some_and(|response| {
            let mut calls = response.tool_calls();
            calls
                .next()
                .is_none_or(|call| call.function.name.as_str() != "submit")
                || calls.next().is_some()
        });
        std::future::ready(if invalid {
            OutcomeAction::replace(Err(ErrorReport::new(
                ErrorKind::Response,
                "未收到唯一的 submit 调用",
            )))
        } else {
            OutcomeAction::Proceed
        })
    }
}

pub(crate) fn extract<T>(model: DynModel<Completion>, rules: &str, input: &str) -> TypedRun<T>
where
    T: schemars::JsonSchema + serde::de::DeserializeOwned + Send + Sync + 'static,
{
    let instructions = format!(
        "调用一次 submit 提交提取结果。按本次规则填写。没有明确默认值时，未提及的可选字段留空，按要求省略或填 null。\n{rules}"
    );
    ExtractorBuilder::<T>::new(model)
        .add_hook(RequireSubmit)
        .build()
        .extract(input)
        .preamble(instructions)
}

pub(crate) fn extraction_error(error: StructuredOutputError) -> AiError {
    match error {
        StructuredOutputError::Prompt(error) => ProviderIssue::from_prompt(&error).into(),
        StructuredOutputError::Deserialization { .. } | StructuredOutputError::EmptyResponse => {
            AiError::InvalidResponse
        }
    }
}
