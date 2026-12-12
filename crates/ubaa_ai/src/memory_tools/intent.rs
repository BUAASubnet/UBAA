//! 语义动作由 Rig 提取。本机只核实证据是否来自本轮本人、是否允许直接执行。
use crate::{MemoryKind, PersonalMemory};

#[derive(Clone)]
pub(super) struct Evidence {
    pub user: String,
    pub reference: Option<String>,
}

pub(super) fn sentence(text: &str) -> &str {
    text.trim().trim_end_matches(['。', '！', '!']).trim_end()
}

pub(super) fn direct_input(user: &str) -> bool {
    plain(user) && !user.contains(['“', '”', '「', '」', '"', '《', '》', '`'])
}

fn affirmative(instruction: &str) -> bool {
    !instruction.contains(['不', '别', '勿', '？', '?', '吗'])
        && !["是否", "假设", "如果"]
            .iter()
            .any(|s| instruction.contains(s))
}

// Rig 决定意图。本机只允许以独立的动作谓词作为直接授权证据，礼貌词和普通请求不算。
// 不能从第一人称经历或已完成陈述中截取同形动词冒充本轮委托。
fn action_evidence(user: &str, action: &str, erase: bool) -> bool {
    // 语义核对不能用「推荐」「查看」等其他动作代替记忆授权；这里只校验动作词根，不据此路由。
    let relevant = if erase {
        action.contains(['忘', '删', '除', '抹'])
    } else {
        !action.contains('忘')
            && (action.contains(['记', '存'])
                || action.contains("心上")
                || (action.contains('收') && user.contains("记忆")))
    };
    if !relevant || action.trim() != action || action == "记忆" {
        return false;
    }
    let Some((before, after)) = user.split_once(action) else {
        return false;
    };
    let lead = before
        .rsplit(['，', ',', '。', '；', ';'])
        .next()
        .unwrap_or_default()
        .trim();
    !action.starts_with('我')
        && !action.ends_with('过')
        && !after.starts_with(['了', '过'])
        && !lead.ends_with(['已', '曾'])
        && !lead.ends_with("已经")
        && !matches!(lead, "我" | "本人")
        && !after.contains(action)
}

impl Evidence {
    pub fn stated(&self, text: &str) -> bool {
        self.user.contains(text)
            || self
                .reference
                .as_deref()
                .is_some_and(|r| sentence(r) == text)
    }

    /// 指令与要保存的陈述必须分别有据，不能只靠模型声明“用户已同意”。
    pub fn explicit(
        &self,
        statement: &str,
        topic: &str,
        directive: Option<&str>,
        study: Option<&crate::MemoryStudy>,
    ) -> bool {
        if !direct_input(&self.user)
            || !self.stated(statement)
            || statement.starts_with('请')
            || statement.contains(['。', '？', '?', '！', '!', '；', ';'])
            || statement.split(['，', ',']).skip(1).any(|part| {
                !study.is_some_and(|goal| {
                    goal.progress
                        .is_some_and(|progress| part.contains(&format!("{progress}%")))
                        || goal
                            .due_date
                            .as_ref()
                            .is_some_and(|date| part.contains(date))
                })
            })
            || !self.user.contains(topic_name(topic)) && !statement.contains(topic_name(topic))
        {
            return false;
        }
        let instruction = self.user.replacen(statement, "", 1);
        affirmative(&instruction)
            && directive.is_some_and(|verb| {
                let Some((_, after)) = instruction.split_once(verb) else {
                    return false;
                };
                // 同一条消息先陈述甲，后要求记住乙时，不能把后面的委托套在甲上。
                !(after.starts_with('我') && self.user.find(statement) < self.user.find(verb))
                    && action_evidence(&self.user, verb, false)
            })
    }

    pub fn refuses_suggestion(&self, statement: &str) -> bool {
        let rest = self.user.replacen(statement, "", 1);
        rest.split(['，', ',', '。', '；', ';'])
            .any(|part| !affirmative(part) && part.contains(['记', '存']))
    }

    pub fn deletion(&self, topic: &str, directive: Option<&str>) -> bool {
        let name = topic_name(topic);
        direct_input(&self.user)
            && concrete(topic)
            && self.user.contains(name)
            && affirmative(&self.user)
            && directive.is_some_and(|verb| {
                self.user.replacen(name, "", 1).contains(verb)
                    && action_evidence(&self.user, verb, true)
            })
    }
}

// 允许陈述中的时刻，不把通知或键值对的分隔符当作用户本人的口述。
fn only_clock_colons(text: &str) -> bool {
    let boundary = |c: char| !c.is_ascii_digit();
    text.match_indices([':', '：']).all(|(at, colon)| {
        let hour = text[..at].rsplit(boundary).next().unwrap_or_default();
        let minute = text[at + colon.len()..]
            .split(boundary)
            .next()
            .unwrap_or_default();
        minute.len() == 2
            && hour.len() <= 2
            && hour.parse::<u8>().is_ok_and(|h| h < 24)
            && minute.parse::<u8>().is_ok_and(|m| m < 60)
    })
}

// 工具只处理短的自然语言内容。凭据、结构化键值和不透明标识都不作记忆正文。
pub(super) fn plain(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    !text.is_empty()
        && text.chars().count() <= 160
        && !text.contains(['=', '{', '}', '\n', '\r'])
        && only_clock_colons(text)
        && ![
            "密码",
            "密钥",
            "口令",
            "验证码",
            "令牌",
            "cookie",
            "password",
            "token",
            "bearer",
            "api_key",
            "api-key",
            "api key",
            "apikey",
            "sk-",
        ]
        .iter()
        .any(|word| lower.contains(word))
        && !text
            .split(|c: char| !c.is_ascii_alphanumeric() && c != '-' && c != '_')
            .any(|word| word.len() >= 24)
}

pub(super) fn topic_name(topic: &str) -> &str {
    topic.strip_suffix("偏好").unwrap_or(topic).trim()
}

pub(super) fn concrete(topic: &str) -> bool {
    let name = topic_name(topic);
    plain(topic)
        && name.chars().count() >= 2
        && topic.chars().count() <= 24
        && !matches!(
            name,
            "全部"
                | "所有"
                | "所有的"
                | "全部的"
                | "记忆"
                | "个人记忆"
                | "一切"
                | "我的"
                | "*"
        )
}

pub(super) fn matches_target(target: &str, entry: &PersonalMemory) -> bool {
    match entry.kind {
        MemoryKind::Preference => topic_name(&entry.topic) == topic_name(target),
        MemoryKind::Goal | MemoryKind::LearningExperience => {
            !target.ends_with("偏好") && entry.topic == target
        }
    }
}

/// 保留本轮逐字证据。选座习惯按统一主题保存，避免跨轮要求复述原话。
#[derive(Clone, Copy)]
pub(super) struct Topic<'a> {
    pub literal: &'a str,
    pub seating: bool,
}

impl<'a> Topic<'a> {
    pub fn name(self) -> &'a str {
        if self.seating { "选座" } else { self.literal }
    }
    pub fn grouped(self) -> bool {
        self.seating && topic_name(self.literal) != self.name()
    }
}
