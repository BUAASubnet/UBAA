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
    SsoPaused,
    Grades,
    Homework {
        judge: bool,
        count: usize,
    },
}

impl Alert {
    pub(super) fn channel(&self) -> &'static str {
        match self {
            Self::Mail { .. } | Self::Summary(_) | Self::Rebind => "mail",
            _ => "campus_updates",
        }
    }
    pub(super) fn mergeable(&self) -> bool {
        matches!(
            self,
            Self::Mail { .. } | Self::Summary(_) | Self::Grades | Self::Homework { .. }
        )
    }

    pub(super) fn coalesce(alerts: &mut Vec<Self>) {
        let mail = alerts.iter().map(Self::mail_count).sum::<usize>();
        if mail >= 3 {
            alerts.retain(|alert| alert.mail_count() == 0);
            alerts.push(Self::Summary(mail));
        }
        let mut grades = false;
        alerts.retain(|alert| {
            !matches!(alert, Self::Grades) || !std::mem::replace(&mut grades, true)
        });
        for judge in [false, true] {
            let count = alerts
                .iter()
                .filter_map(|a| match a {
                    Self::Homework {
                        judge: source,
                        count,
                    } if *source == judge => Some(*count),
                    _ => None,
                })
                .sum::<usize>();
            if count >= 3 {
                alerts.retain(
                    |a| !matches!(a, Self::Homework { judge: source, .. } if *source == judge),
                );
                alerts.push(Self::Homework { judge, count });
            }
        }
    }

    fn mail_count(&self) -> usize {
        match self {
            Self::Mail { .. } => 1,
            Self::Summary(n) => *n,
            _ => 0,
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
        let redacted_body = match self {
            Self::Grades => "有新出成绩，点击查看",
            Self::Homework { .. } => "有新作业动态，点击查看",
            Self::SsoPaused => "请打开 UBAA 核验学校账号登录状态",
            _ => "打开应用查看详情",
        };
        let (title, body) = match self {
            Self::Grades => ("成绩更新".into(), redacted_body.into()),
            Self::Homework { count, .. } => (
                if count >= 3 {
                    format!("收到 {count} 项新作业")
                } else {
                    "作业动态".into()
                },
                redacted_body.into(),
            ),
            Self::SsoPaused => ("后台成绩与作业刷新已暂停".into(), redacted_body.into()),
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
            redacted_body,
            hide_details_on_lock_screen: g.hide_details_on_lock_screen,
            deep_link,
        }
    }
}
