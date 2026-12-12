//! 授权只看宿主传入的本轮用户原话。模型提供的参数只用于匹配，不补充授权。
use crate::{MemoryKind, PersonalMemory};

pub(super) enum Intent {
    Task,
    Blocked,
    Remember(Option<String>),
    Show,
    Forget(String),
}

pub(super) fn sentence(text: &str) -> &str {
    text.trim().trim_end_matches(['。', '！', '!']).trim_end()
}

impl Intent {
    pub(super) fn user_turn(user: &str, reference: Option<&str>) -> Self {
        let user = sentence(user);
        let request = user.strip_prefix('请').unwrap_or(user).trim_start();
        let request = request.strip_prefix("帮我").unwrap_or(request).trim_start();
        // 否定的是保存动作时连确认也不发起；「我不喜欢早八」中的否定属于记忆正文。
        if request
            .split(['，', ',', '。', '；', ';', '\n'])
            .any(|clause| {
                let clause = clause.trim_start().trim_start_matches('请').trim_start();
                let command = clause.strip_prefix("以后").unwrap_or(clause).trim_start();
                command.starts_with(['不', '别', '勿']) && command.contains(['记', '存'])
            })
        {
            return Self::Blocked;
        }
        if let Some(target) = request
            .strip_prefix("忘掉")
            .or_else(|| request.strip_prefix("忘记"))
        {
            return Self::Forget(target.trim().to_owned());
        }
        if request.contains("记忆") || request.contains("记住了什么") || request.contains("记得我")
        {
            return Self::Show;
        }
        if let Some(text) = request.strip_prefix("记住") {
            return Self::statement(text.trim_start_matches([' ', '：', ':']), true);
        }
        // 指代必须是完整的肯定指令，不能从「以后……记住这点」中略去任意修饰语。
        let (statement, instruction) = request
            .split_once(['，', ',', '。'])
            .map_or((None, request), |(text, tail)| (Some(text), tail.trim()));
        if matches!(instruction, "以后记住这点" | "以后安排自习记住这点") {
            return statement
                .or(reference)
                .map_or(Self::Remember(None), |text| Self::statement(text, false));
        }
        // 引用中的指令只能提出待确认的推断。其余未匹配的记忆指令（包括否定）不得转入推断写入。
        if request.contains("记住") {
            if let Some((lead, quote)) = request.split_once(['：', ':'])
                && !lead.contains("记住")
                && quote.trim_start().starts_with("请记住")
            {
                return Self::Remember(None);
            }
            return Self::Blocked;
        }
        Self::Task
    }

    fn statement(text: &str, direct: bool) -> Self {
        let statement = sentence(text);
        if statement.contains("记住")
            || statement.contains(['，', ',', '。', '！', '!', '；', ';', '？', '?', '\n', '\r'])
        {
            return Self::Blocked;
        }
        // 直接说“记住不喜欢早八”时可以省略主语。指代上一句时仍须明确是本人陈述。
        let preference = direct
            && statement
                .strip_prefix('不')
                .unwrap_or(statement)
                .strip_prefix("喜欢")
                .is_some_and(|object| !object.trim().is_empty());
        let personal = (statement.starts_with('我') || preference)
            && !statement.ends_with(['吗', '么'])
            && plain(statement);
        Self::Remember(personal.then(|| statement.to_owned()))
    }

    pub(super) fn explicit(&self, text: &str, topic: &str) -> bool {
        // 逐字引用也不能让模型把用户的话自行归到另一个任务下。
        matches!(self, Self::Remember(Some(original)) if original == sentence(text) && original.contains(topic_name(topic)))
    }
}

// 工具只处理短的自然语言内容。凭据、结构化键值和不透明标识都不作记忆正文。
pub(super) fn plain(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    !text.is_empty()
        && text.chars().count() <= 160
        && !text.contains(['=', '{', '}', '\n', '\r', ':', '：'])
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
