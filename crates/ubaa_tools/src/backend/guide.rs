use super::GuideTopic;
use std::collections::HashSet;
fn pairs(text: &str) -> HashSet<(char, char)> {
    text.chars().zip(text.chars().skip(1)).collect()
}
pub(super) fn search(prompt: Option<&str>) -> Vec<GuideTopic> {
    let query = prompt
        .unwrap_or_default()
        .to_lowercase()
        .split_whitespace()
        .collect::<String>();
    let pairs = pairs(
        &query
            .replace("学院路", " ")
            .replace("沙河", " ")
            .replace("校区", " "),
    );
    let mut hits = Vec::new();
    for &(source, title, terms, text) in FACTS {
        let campuses: Vec<_> = ["学院路", "沙河"]
            .into_iter()
            .filter(|name| query.contains(name))
            .collect();
        if source == "study" {
            if query.contains("研究生") && !query.contains("本科") {
                continue;
            }
        } else if campuses.is_empty() {
            if query.contains("杭州") || query.contains("雄安") {
                continue;
            }
        } else if source != "repair"
            && !campuses.iter().any(|name| match source {
                "shahe" => *name == "沙河",
                "xueyuan" => *name == "学院路",
                _ => title.contains(name),
            })
        {
            continue;
        }
        if source == "hall"
            && (["春季", "春学期", "暑期", "寒假", "暑假", "下学期"]
                .iter()
                .any(|name| query.contains(name))
                || query.as_bytes().windows(4).any(|part| {
                    part.starts_with(b"20")
                        && part.iter().all(u8::is_ascii_digit)
                        && part != b"2026"
                }))
        {
            continue;
        }
        let exact = terms
            .to_lowercase()
            .split_whitespace()
            .filter(|term| query.contains(term))
            .count();
        let overlap = self::pairs(&format!("{title} {text}").to_lowercase())
            .intersection(&pairs)
            .count();
        if prompt.is_none() || exact > 0 || overlap >= 2 {
            hits.push((
                exact + overlap,
                GuideTopic {
                    topic: title.into(),
                    summary: text.into(),
                },
            ));
        }
    }
    hits.sort_by_key(|row| std::cmp::Reverse(row.0));
    hits.into_iter().map(|row| row.1).collect()
}

const FACTS: &[(&str, &str, &str, &str)] = &[
    (
        "xueyuan",
        "阅览与自习空间",
        "自习 阅览 学习空间 桌椅 馆藏 图书馆设施 图书馆服务",
        "学院路馆调整了馆藏布局，增加了阅览桌椅和休闲家具。该报道未说明插座配置或当前开放时段。",
    ),
    (
        "shahe",
        "阅览区供电",
        "充电 插电 插座 电源 USB 自习 图书馆设施",
        "阅览区每个座位都配有电源插座，报道也提到了五孔插座和 USB 接口。",
    ),
    (
        "shahe",
        "独立学习空间",
        "安静 隔板 自习 一楼 暖光 学习空间",
        "一层西边的阅学区设有带隔板的座位，采用暖色照明。",
    ),
    (
        "shahe",
        "小组讨论与通话",
        "研讨 讨论室 研讨间 研讨舱 电话舱 学习空间",
        "地上楼层设有 30 间研讨间、37 个研讨舱和 8 个电话舱。",
    ),
    (
        "shahe",
        "馆藏位置",
        "学者文库 航空文献 特色馆藏 二楼 六楼",
        "二层西边陈列北航学者著作，北边可查特色航空文献；六层南、北阅览室有航空航天学科资料。",
    ),
    (
        "shahe",
        "阅览与借还",
        "自助借还 借书 还书 座位管理 查座 图书馆服务",
        "馆内设自助借还设备和检索终端，手机端能查看座位状态。",
    ),
    (
        "hall",
        "学院路综合服务大厅",
        "服务大厅 办事大厅 取号 人工窗口 自助服务区",
        "人工窗口 08:00–12:00、14:00–18:00，取号分别截止到 11:45、17:45。自助区全天开放，咨询电话 82315958。",
    ),
    (
        "hall",
        "沙河综合服务大厅",
        "服务大厅 办事大厅 取号 人工窗口 自助服务区",
        "人工窗口 08:30–11:30、14:00–17:30，取号分别截止到 11:15、17:15。自助区全天开放，咨询电话 61716599。",
    ),
    (
        "repair",
        "线上报修",
        "报修 维修 漏水 随手拍 水龙头",
        "用“随手拍”小程序拍照提交，可在线跟踪接单、维修和评价进度。",
    ),
    (
        "repair",
        "后勤问询和意见反馈",
        "随手拍+ 诉求 意见反馈 后勤 问询 iHome",
        "两校区部分教室、场馆等处的“随手拍+”专用二维码可用于问询或反馈。总务部也收集 iHome 平台的意见。",
    ),
    (
        "study",
        "学业审核依据",
        "学籍 学籍管理 学业审核 培养方案 有效学分",
        "审核看主修专业培养方案内的有效学分是否达标。报道没有给出个人应修分数。",
    ),
    (
        "study",
        "学业预警与帮扶",
        "学业困难 辅导员 课程辅导 学业预警",
        "学校设有学业预警。遇到学习困难可联系辅导员沟通，课程问题可向任课教师寻求辅导和答疑。",
    ),
];

#[test]
fn library_power_facts_are_campus_specific() {
    assert_eq!(search(Some("沙河图书馆插座"))[0].topic, "阅览区供电");
    for prompt in ["学院路图书馆插座", "杭州图书馆插座"] {
        assert!(
            search(Some(prompt))
                .iter()
                .all(|fact| fact.topic != "阅览区供电")
        );
    }
}
