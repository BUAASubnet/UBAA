use super::{ToolError, ToolOutput};
use crate::agent::runtime::{ReceiptView, RefRecord};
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
    FileDelivery(crate::agent::runtime::FileDeliveryCard),
    Read(crate::HistoryCardView),
    Receipt(ReceiptView),
}

pub struct ToolProjection {
    pub(crate) model_view: ToolOutput,
    pub(crate) model_images: Vec<rig_core::message::Image>,
    pub ui_cards: Vec<UiCard>,
    pub local_refs: Vec<RefRecord>,
}

impl ToolProjection {
    /// # Errors
    /// 模型视图含禁止向模型发送的内部字段。
    pub fn new(model_view: ToolOutput) -> Result<Self, ToolError> {
        if !safe(&serde_json::json!(model_view)) {
            return Err(ToolError::unavailable());
        }
        Ok(Self {
            model_view,
            model_images: vec![],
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
                    | "idcard"
                    | "schoolid"
                    | "identitynumber"
                    | "rawresponse"
                    | "localpath"
                    | "accountid"
                    | "orderid"
                    | "canonicalobjectkey"
                    | "hostresourcetoken"
            ) && safe(value)
        }),
        Value::Array(items) => items.iter().all(safe),
        _ => true,
    }
}
