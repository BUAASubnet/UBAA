use schemars::JsonSchema;
use serde::Deserialize;

#[derive(Deserialize, JsonSchema, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub(super) enum Intent {
    Query,
    Inspect,
    Open,
    Change,
    Play,
    Other,
}

/// 仅开放已接线的查询和单项操作。目标不接受 URL、凭据、账号、服务地址或资源标识。
#[derive(Clone, Copy, Debug, Deserialize, JsonSchema, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum GuideCommand {
    /// 校历节次作息
    BellTimes,
    /// 图书馆座位使用
    SeatHelp,
    /// 北京研讨室
    RoomHelp,
    /// 杭州场馆
    HangzhouHelp,
    /// 博雅选课与资格
    BoyaHelp,
    /// 博雅考勤
    AttendanceHelp,
    /// 成绩统计
    GradesHelp,
    /// 财务到账
    FinanceHelp,
    /// 批量评教
    EvaluationHelp,
    /// 空教室使用
    ClassroomHelp,
    /// 阳光打卡提醒
    ExerciseHelp,
    /// 图书续借
    LoanHelp,
    /// 云打印取件
    PrintHelp,
    /// 取回扫描件
    ScanHelp,
    /// 桌面组件
    WidgetHelp,
    /// 课程主页
    HubHelp,
    /// 博雅退选
    DropHelp,
    /// 每日课程签到时间
    SigninHelp,
    /// SPOC作业和课件
    CourseHelp,
    /// 课堂直播回放
    ReplayHelp,
    /// 希冀作业
    JudgeHelp,
    /// 北航云盘
    DriveHelp,
    /// 日程与日历导出
    AgendaHelp,
    /// 课表与考试
    ExamHelp,
    /// iHome诉求
    IhomeHelp,
    /// 连接路线
    NetworkHelp,
    /// 缓存清理影响
    CacheHelp,
    /// 校方公开资料与校规，含图书馆空间、办事、报修、学籍。可同问多个主题；各 Help 项仅限 UBAA 用法。
    PublicCampus,
    /// 当前外观
    Appearance,
    /// 当前校区偏好
    CampusPreference,
    /// 本机缓存占用
    CacheUsage,
    /// 产品改进统计状态
    Telemetry,
    /// 阳光打卡首页提醒状态
    ReminderStatus,
    /// 应用版本
    Version,
    /// 首页
    Home,
    /// 学习
    Study,
    /// 日程
    Agenda,
    /// 校园
    Campus,
    /// 我的
    Me,
    /// 设置
    Settings,
    /// 数据与隐私
    Privacy,
    /// 关于
    About,
    /// 我的资料
    Profile,
    /// 模型服务
    Models,
    /// 隐私政策全文
    Policy,
    /// 诊断信息页面
    Diagnostics,
    /// 历史对话
    History,
    /// 个人记忆管理页
    Memories,
    /// 助手同步设置页
    SyncSettings,
    /// 课程主页
    Course,
    /// 全部作业
    Assignments,
    /// 按来源浏览课程
    Sources,
    /// 课表
    Schedule,
    /// 考试
    Exam,
    /// 成绩
    Grades,
    /// 博雅
    Boya,
    /// 空教室
    Classroom,
    /// SPOC作业
    Spoc,
    /// 希冀
    Judge,
    /// 图书馆座位
    Libbook,
    /// 每日课程
    Signin,
    /// 当前校区场馆
    Venues,
    /// 北京研讨室预约页
    BeijingRooms,
    /// 杭州国际校园场馆页
    HangzhouSpaces,
    /// 阳光打卡
    Ygdk,
    /// 评教
    Evaluation,
    /// 北航云盘
    Drive,
    /// 图书馆云打印
    Printing,
    /// iHome
    Ihome,
    /// 体测
    Health,
    /// 财务
    Finance,
    /// 当前借阅
    Loans,
    /// 开源项目
    Project,
    /// 反馈建议
    Feedback,
    /// 用户群公开邀请页
    UserGroup,
    /// 文件工具
    Files,
    /// 浅色模式
    Light,
    /// 深色模式
    Dark,
    /// 跟随系统
    SystemTheme,
    /// 默认蓝
    Blue,
    /// 靛蓝
    Indigo,
    /// 青碧
    Teal,
    /// 紫罗兰
    Purple,
    /// 玫红
    Rose,
    /// 石墨
    Graphite,
    /// 自动识别校区
    AutoCampus,
    /// 北京校区
    Beijing,
    /// 杭州校区
    Hangzhou,
    /// 清理本账号学校业务缓存
    ClearCache,
    /// 重置网络路线
    ResetRoute,
    /// 关闭产品改进统计
    DisableTelemetry,
    /// 开启阳光打卡首页提醒
    EnableReminder,
    /// 关闭阳光打卡首页提醒
    DisableReminder,
    /// 清空最近使用的功能
    ResetRecent,
    /// 清除博雅筛选偏好
    ResetBoya,
    /// 导出日历
    ExportAgenda,
    /// 播放课堂回放
    Replay,
    /// 播放课堂直播
    Live,
}
impl GuideCommand {
    #[must_use]
    pub fn read_only(self) -> bool {
        matches!(self.kind(), Intent::Query | Intent::Inspect)
    }
    pub(super) fn kind(self) -> Intent {
        match self {
            Self::BellTimes
            | Self::SeatHelp
            | Self::RoomHelp
            | Self::HangzhouHelp
            | Self::BoyaHelp
            | Self::AttendanceHelp
            | Self::GradesHelp
            | Self::FinanceHelp
            | Self::EvaluationHelp
            | Self::ClassroomHelp
            | Self::ExerciseHelp
            | Self::LoanHelp
            | Self::PrintHelp
            | Self::ScanHelp
            | Self::WidgetHelp
            | Self::HubHelp
            | Self::DropHelp
            | Self::SigninHelp
            | Self::CourseHelp
            | Self::ReplayHelp
            | Self::JudgeHelp
            | Self::DriveHelp
            | Self::AgendaHelp
            | Self::ExamHelp
            | Self::IhomeHelp
            | Self::NetworkHelp
            | Self::CacheHelp
            | Self::PublicCampus => Intent::Query,
            Self::Appearance
            | Self::CampusPreference
            | Self::CacheUsage
            | Self::Telemetry
            | Self::ReminderStatus
            | Self::Version => Intent::Inspect,
            Self::Home
            | Self::Study
            | Self::Agenda
            | Self::Campus
            | Self::Me
            | Self::Settings
            | Self::Privacy
            | Self::About
            | Self::Profile
            | Self::Models
            | Self::Policy
            | Self::Diagnostics
            | Self::History
            | Self::Memories
            | Self::SyncSettings
            | Self::Course
            | Self::Assignments
            | Self::Sources
            | Self::Schedule
            | Self::Exam
            | Self::Grades
            | Self::Boya
            | Self::Classroom
            | Self::Spoc
            | Self::Judge
            | Self::Libbook
            | Self::Signin
            | Self::Venues
            | Self::BeijingRooms
            | Self::HangzhouSpaces
            | Self::Ygdk
            | Self::Evaluation
            | Self::Drive
            | Self::Printing
            | Self::Ihome
            | Self::Health
            | Self::Finance
            | Self::Loans
            | Self::Project
            | Self::Feedback
            | Self::UserGroup
            | Self::Files => Intent::Open,
            Self::Light
            | Self::Dark
            | Self::SystemTheme
            | Self::Blue
            | Self::Indigo
            | Self::Teal
            | Self::Purple
            | Self::Rose
            | Self::Graphite
            | Self::AutoCampus
            | Self::Beijing
            | Self::Hangzhou
            | Self::ClearCache
            | Self::ResetRoute
            | Self::DisableTelemetry
            | Self::EnableReminder
            | Self::DisableReminder
            | Self::ResetRecent
            | Self::ResetBoya
            | Self::ExportAgenda => Intent::Change,
            Self::Replay | Self::Live => Intent::Play,
        }
    }
}
