use super::{RefId, ToolError, ToolOutput};
use crate::{
    agent::runtime::{DraftItem, ReceiptView, RefRecord},
    privacy,
};
use serde::Serialize;
use serde_json::Value;

#[derive(Serialize)]
pub struct UntrustedContent {
    untrusted: bool,
    text: String,
}

impl UntrustedContent {
    pub fn new(text: impl Into<String>) -> Self {
        Self {
            untrusted: true,
            text: text.into(),
        }
    }
}

pub enum UiCard {
    Info {
        title: String,
        rows: Vec<(String, String)>,
    },
    Draft {
        draft_ref: RefId,
        items: Vec<DraftItem>,
    },
    Receipt(ReceiptView),
}

pub struct ToolProjection {
    pub(crate) facts: Option<Value>,
    pub(crate) model_view: ToolOutput,
    pub ui_cards: Vec<UiCard>,
    pub local_refs: Vec<RefRecord>,
}

impl ToolProjection {
    #[must_use]
    pub fn host_facts(facts: Value) -> Self {
        Self {
            facts: Some(facts),
            model_view: ToolOutput::new(super::Status::Ok),
            ui_cards: vec![],
            local_refs: vec![],
        }
    }

    /// # Errors
    /// 模型视图含凭据、身份信息或本机路径。
    pub fn new(model_view: ToolOutput) -> Result<Self, ToolError> {
        if !safe(&serde_json::json!(model_view)) {
            return Err(ToolError::unavailable());
        }
        Ok(Self {
            facts: None,
            model_view,
            ui_cards: vec![],
            local_refs: vec![],
        })
    }

    #[must_use]
    pub fn model_view(&self) -> &ToolOutput {
        &self.model_view
    }
}

pub(crate) fn safe(value: &Value) -> bool {
    privacy::check(&value.to_string()).is_ok() && safe_fields(value)
}

fn safe_fields(value: &Value) -> bool {
    match value {
        Value::Object(fields) => fields.iter().all(|(key, value)| {
            !matches!(
                key.to_ascii_lowercase().replace(['_', '-'], "").as_str(),
                "password"
                    | "token"
                    | "accesstoken"
                    | "cookie"
                    | "authorization"
                    | "apikey"
                    | "studentid"
                    | "idcard"
                    | "phone"
                    | "sharecode"
                    | "extractioncode"
                    | "pickupcode"
                    | "studentno"
                    | "schoolid"
                    | "identitynumber"
                    | "rawresponse"
                    | "localpath"
                    | "accountid"
                    | "orderid"
                    | "canonicalobjectkey"
                    | "hostresourcetoken"
            ) && privacy::check(key).is_ok()
                && safe_fields(value)
        }),
        Value::Array(items) => items.iter().all(safe_fields),
        Value::String(text) => {
            privacy::check(text).is_ok()
                && ![
                    "/Users/",
                    "/home/",
                    "/private/",
                    "/tmp/",
                    "/storage/emulated/",
                    "/data/user/",
                    "/var/mobile/",
                    "content://",
                    "file://",
                    ":\\",
                    "提取码",
                ]
                .iter()
                .any(|part| text.contains(part))
                && !serde_json::from_str::<Value>(text).is_ok_and(|inner| {
                    matches!(inner, Value::Array(_) | Value::Object(_)) && !safe(&inner)
                })
        }
        Value::Number(number) => privacy::check(&number.to_string()).is_ok(),
        Value::Bool(_) | Value::Null => true,
    }
}
