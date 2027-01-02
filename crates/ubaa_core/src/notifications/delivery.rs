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
    SsoPaused,
    Grades,
    Homework {
        judge: bool,
        count: usize,
    },
}

impl Alert {
    fn channel(&self) -> &'static str {
        match self {
            Self::Mail { .. } | Self::Summary(_) | Self::Rebind => "mail",
            _ => "campus_updates",
        }
    }
    pub(super) fn render(self, id: String, g: &NotificationGrant) -> Delivery {
        let channel = self.channel();
        let target = match self {
            Self::Grades => "feature&feature=grades",
            Self::Homework { judge: true, .. } => "feature&feature=judge",
            Self::Homework { judge: false, .. } => "feature&feature=spoc",
            Self::SsoPaused => "home",
            Self::Low { .. } | Self::Expired => "utility&utility=dormitory",
            _ => "utility&utility=mail",
        };
        let mut deep_link = format!(
            "ubaa://open?target={target}&owner={}&generation={}&forceRefresh=true",
            g.account_id, g.grant_generation
        );
        let (title, body) = match self {
            Self::Grades => ("成绩更新".into(), "有新出成绩，点击查看".into()),
            Self::Homework { count, .. } => (
                if count >= 3 {
                    format!("收到 {count} 项新作业")
                } else {
                    "作业动态".into()
                },
                "有新作业动态，点击查看".into(),
            ),
            Self::SsoPaused => (
                "后台成绩与作业刷新已暂停".into(),
                "请打开 UBAA 核验学校账号登录状态".into(),
            ),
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
            deep_link,
        }
    }
}
