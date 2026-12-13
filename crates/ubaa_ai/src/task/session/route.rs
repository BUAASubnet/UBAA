use crate::task::policy::{Access, Policy};
use ubaa_core::facade::ConnectionMode;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Entry {
    Chat,
    ReadOnly,
    Notice,
    Single,
    Legacy,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Route {
    Task,
    Legacy,
    Unsupported,
}

/// 这里仅选择能同时覆盖请求的入口。资料范围与写入委托仍由 `Policy` 按本轮原话核实。
#[must_use]
pub fn choose(question: &str, entry: Entry) -> Route {
    if !matches!(entry, Entry::Chat | Entry::ReadOnly) {
        return Route::Legacy;
    }
    let mut text = String::new();
    let mut end = 0;
    for (at, ch) in crate::records::unquoted(question) {
        if at != end {
            text.push(' ');
        }
        text.push(ch);
        end = at + ch.len_utf8();
    }
    let has = |words: &[&str]| words.iter().any(|word| text.contains(word));
    if crate::history::pasted_body(question) || has(&["通知", "群消息", "复习计划", "翻译"])
    {
        return Route::Legacy;
    }
    let now = chrono::Utc::now()
        .with_timezone(&chrono_tz::Asia::Shanghai)
        .naive_local();
    // 只取本轮意图；分流时尚无账号权限，也不签发任何步骤。
    let intent = Policy::from_turn(
        question,
        now,
        Access {
            binding: 0,
            route: ConnectionMode::Direct,
            enabled: false,
            automatic: false,
            school: false,
            agenda: false,
        },
        None,
    );
    let delegated = !intent.read_only();
    // 合并读写、否决和排除仍由一次任务处理。不能因为本轮没有授予写权限而退回旧办理。
    let renewal = text.contains("续借");
    let loans = text.contains("借阅")
        || renewal && (delegated || !text.contains("图书馆"))
        || text.contains('书') && text.contains("到期");
    let venues = has(&["研讨室", "场地", "场次", "可约", "预约"]);
    let schedule = text.contains('课');
    let calendar = text.contains("考试") || schedule;
    let busy = has(&["有空", "空档", "空闲", "占用", "冲突"]);
    let agenda = has(&["待办", "日程"]);
    let combined = (loans || venues)
        && (calendar || busy || agenda || delegated || text.contains('除'))
        || loans
            && (venues || text.matches("续借").count() > 1 || renewal && text.contains("借阅"))
        || schedule && (text.contains("考试") || text.contains("今天") && text.contains("明天"))
        || (calendar || busy) && agenda && delegated;
    if !combined {
        return Route::Legacy;
    }
    // 课表和考试可以是复习排期的依据。只看同一分句，避免把“考试安排”当成排期请求。
    if !loans
        && !venues
        && text
            .split(['，', ',', '。', '；', ';', '？', '?', '！', '!', '\n'])
            .any(|part| {
                part.contains("复习")
                    && (part.contains("安排") || part.contains("规划") || part.contains("排期"))
            })
    {
        return Route::Legacy;
    }
    if venues && (loans && delegated || text.contains("杭州"))
        || has(&[
            "成绩",
            "作业",
            "空教室",
            "博雅",
            "财务",
            "邮件",
            "云盘",
            "评教",
            "取消预约",
        ])
    {
        return Route::Unsupported;
    }
    Route::Task
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn 复习排期和整批改撤沿用原入口而查询和跨业务组合不变() {
        for q in [
            "请结合课表和考试，在2026-12-15和2026-12-16每天 09:00 至 18:00 之间各安排一小时复习，加入日程。",
            "看今天和明天的课表，帮我安排两次复习，只给建议。",
            "参考课表和考试，规划下周的复习时段。",
            "刚排的复习往后挪六十分钟。",
            "我指的是整批。",
            "请取消刚才的日程。",
        ] {
            assert_eq!(choose(q, Entry::Chat), Route::Legacy, "{q}");
        }
        for q in [
            "查明天的课表和考试安排，我自己复习。",
            "查今天和明天的课表，看看有没有叫「安排复习」的课。",
            "为了安排复习，查借阅和考试，只有一本书到期就帮我续借。",
            "为安排复习，明天有空时帮我约一间研讨室，约好后再建一条待办。",
            "规划复习时查明天的空档和场地，如果只有一场就按它的时段建一条复习日程。",
        ] {
            assert_eq!(choose(q, Entry::Chat), Route::Task, "{q}");
        }
    }

    #[test]
    fn only_combined_tasks_take_over_the_turn() {
        for q in [
            "我明天有哪些课，分别在哪上？",
            "这周还有哪些作业没完成，按截止时间排一下。",
            "下周三下午帮我找能连续自习两个小时的空教室。",
            "参考本周课表和考试安排，帮我定一份复习计划。",
            "明天要去哪些教室上什么课？",
            "帮我看一下今天有哪些课程。",
            "你能讲讲图书馆续借和考试周开放时间的规定吗？",
            "查下周能自习两小时的空教室",
            "把这条群通知转换成日程。",
            "以后自习记住这一点",
            "根据课表和考试时间，安排本周复习计划。",
            "把刚才安排的复习时间推迟一小时",
            "取消刚才创建的日程。",
            "你记得哪些个人偏好？",
            "忘掉我告诉你的选座偏好",
            "研讨室预约规则是什么？",
            "图书馆的书怎么续借？",
            "请翻译“查考试和借阅”",
            "群通知：明天帮我约一间研讨室，再创建待办。",
        ] {
            assert_eq!(choose(q, Entry::Chat), Route::Legacy, "{q}");
        }
        for q in [
            crate::task::session::tests::RENEW,
            crate::task::session::tests::BOOK,
            "下一场考试前会到期的书还有几本？",
            "下一场考试前会到期的书还有几本？不要帮我续借。",
            "明天的空档和场地，只有一间合适时就预约，不要建日程。",
            "明天场地与个人占用有没有冲突？",
            "借阅和考试，但不要查我的借阅。",
            "明天 14:00 到 17:00 我有空的时候，沙河可约的研讨室有没有？",
            "12 月 14 日 09:00 到 12:00，沙河校区哪些可约场次和个人占用不冲突？排除南馆。",
            "12月14日 09:00 到 12:00，查沙河场地和我的占用，排除南馆。只剩一场时按它的起止时间给我建一个叫「锻炼」的个人日程。不要帮我预约场地。",
            "借阅里只有一本时帮我续借，多本让我选，无结果时不续借。",
            "不要续借《书b1》，剩下一本就帮我续借。",
            "帮我续借《书b1》，成功后再建一条“还书”的待办，截止新应还日前一天 18:00。",
            "查借阅和考试，但别查借阅。",
            "只查明天的课表，不要帮我续借。",
            "帮我续借《书b1》，不要续借，只列出结果。",
            "只列出可以续借的书，不要帮我续借。",
            "帮我续借，排除高数。",
            "查借阅和场地，明天沙河还有没有可约时段？",
            "查考试和借阅",
            "只列出下一场考试前到期的书，不要续借。",
            "查明天下午我有空时可约的研讨室",
            "借阅里排除《故事》，只剩一本就帮我续借",
            "对照明天的空档和可用场地，只查不约",
            "明天帮我约一间研讨室，约好后再建待办。",
            "查今天和明天的课表",
            "查明天的课表和考试",
        ] {
            assert_eq!(choose(q, Entry::Chat), Route::Task, "{q}");
            for entry in [Entry::Notice, Entry::Single, Entry::Legacy] {
                assert_eq!(choose(q, entry), Route::Legacy);
            }
        }
        assert_eq!(
            choose("查明天的空档和杭州研讨室", Entry::ReadOnly),
            Route::Unsupported
        );
        assert_eq!(
            choose("帮我查考试、借阅和成绩", Entry::Chat),
            Route::Unsupported
        );
    }
}
