use serde::{Deserialize, Serialize};

/// 客户端所有请求使用的网络路线。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, Eq, Hash, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum ConnectionMode {
    /// 直接访问上游服务。
    Direct,
    /// 通过北航 `WebVPN` 网关访问上游服务。
    WebVpn,
}

/// 内部使用的路线策略。GUI 全线使用 `Auto` 在 Core 内部解析，固定路线仅用于内部与专用命令行工具。
#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum RoutePolicy {
    /// 根据当前校园网关可达性信号和功能矩阵解析。
    #[default]
    Auto,
    /// 使用上游直连路线。
    Direct,
    /// 使用北航 `WebVPN` 网关路线。
    WebVpn,
}

/// 注册到路由矩阵中的只读功能名称。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum ReadonlyFeature {
    /// 门户身份及校园账户指标。
    Portal,
    /// 网费自助流量查询。
    Network,
    /// 学生财务收入查询。
    Finance,
    /// 宿舍与房间电量查询。
    Dormitory,
    /// iHome 校园诉求。
    Ihome,
    /// 健康云体测成绩。
    #[serde(rename = "health_cloud")]
    HealthCloud,
    /// 博雅课程只读查询。
    Bykc,
    /// 研讨室预约只读查询。
    Cgyy,
    /// 图书馆座位只读查询。
    LibBook,
    /// 图书馆当前借阅与续借。
    Library,
    /// 阳光打卡只读查询。
    Ygdk,
    /// 课堂签到状态查询。
    Signin,
    /// 课表和教学周操作。
    Schedule,
    /// 考试安排。
    Exam,
    /// 成绩列表操作。
    Grades,
    /// 空闲教室查询。
    Classroom,
    /// SPOC 作业查询。
    Spoc,
    /// SPOC 课程的课堂直录播。
    #[serde(rename = "spoc_classroom")]
    SpocClassroom,
    /// 希冀作业查询。
    Judge,
    /// 教学评教查询。
    Evaluation,
    /// 随手拍报修、咨询诉求与评价。
    Repair,
}

impl ReadonlyFeature {
    /// 稳定的配置键。
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Portal => "portal",
            Self::Network => "network",
            Self::Finance => "finance",
            Self::Dormitory => "dormitory",
            Self::Ihome => "ihome",
            Self::HealthCloud => "health_cloud",
            Self::Bykc => "bykc",
            Self::Cgyy => "cgyy",
            Self::LibBook => "libbook",
            Self::Library => "library",
            Self::Ygdk => "ygdk",
            Self::Signin => "signin",
            Self::Schedule => "schedule",
            Self::Exam => "exam",
            Self::Grades => "grades",
            Self::Classroom => "classroom",
            Self::Spoc => "spoc",
            Self::SpocClassroom => "spoc_classroom",
            Self::Judge => "judge",
            Self::Evaluation => "evaluation",
            Self::Repair => "repair",
        }
    }
}
