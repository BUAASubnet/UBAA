use super::NotificationGrant;
use crate::{cache::CachedMeterSource, domain::MeterKind, features::dormitory::meter_kind_label};
use serde::{Deserialize, Serialize};

#[derive(Serialize)]
pub struct PollResult {
    pub status: &'static str,
    pub deliveries: Vec<Delivery>,
}

#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct Delivery {
    pub id: String,
    pub channel: &'static str,
    pub title: String,
    pub body: String,
    pub redacted_title: &'static str,
    pub redacted_body: &'static str,
    pub hide_details_on_lock_screen: bool,
    pub deep_link: String,
}

#[derive(Serialize, Deserialize)]
pub(super) enum Alert {
    Mail {
        uid: u32,
        sender: String,
        subject: String,
    },
    Summary(usize),
    Rebind,
    Low {
        kind: MeterKind,
        source: CachedMeterSource,
        id: i64,
        kwh: f64,
    },
    Expired,
}

impl Alert {
    pub(super) fn channel(&self) -> &'static str {
        match self {
            Self::Low { .. } | Self::Expired => "campus_updates",
            _ => "mail",
        }
    }
    pub(super) fn count(&self) -> usize {
        match self {
            Self::Mail { .. } => 1,
            Self::Summary(n) => *n,
            _ => 0,
        }
    }
    pub(super) fn render(self, id: String, g: &NotificationGrant) -> Delivery {
        let channel = self.channel();
        let utility = if channel == "mail" {
            "mail"
        } else {
            "dormitory"
        };
        let mut deep_link = format!(
            "ubaa://open?target=utility&utility={utility}&owner={}&generation={}&forceRefresh=true",
            g.account_id, g.grant_generation
        );
        let (title, body) = match self {
            Self::Mail {
                uid,
                sender,
                subject,
            } => {
                deep_link.push_str("&openUid=");
                deep_link.push_str(&uid.to_string());
                (
                    if sender.trim().is_empty() {
                        "收到新邮件".into()
                    } else {
                        sender
                    },
                    subject,
                )
            }
            Self::Summary(n) => (format!("收到 {n} 封新邮件"), "打开应用查看".into()),
            Self::Rebind => (
                "校园邮箱需要重新绑定".into(),
                "请打开应用更新客户端专用密码".into(),
            ),
            Self::Low { kind, kwh, .. } => {
                let label = meter_kind_label(kind);
                (
                    format!("宿舍{label}剩余电量不足"),
                    format!("{label}剩余 {kwh} 度电"),
                )
            }
            Self::Expired => (
                "宿舍电表绑定已超过 30 天，请打开应用核验".into(),
                String::new(),
            ),
        };
        Delivery {
            id,
            channel,
            title,
            body,
            redacted_title: if channel == "mail" {
                "校园邮箱"
            } else {
                "校园动态"
            },
            redacted_body: "打开应用查看详情",
            hide_details_on_lock_screen: g.hide_details_on_lock_screen,
            deep_link,
        }
    }
}
