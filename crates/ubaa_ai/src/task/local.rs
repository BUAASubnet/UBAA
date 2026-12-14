//! 宿主按参数查询或办理本机对象，返回脱敏结构化业务事实、短引用与核实回执。
mod observation;
pub use observation::{FactEntry, Observation, RecordResult};
mod personal;
pub use personal::{MemoryOp, Note};
mod planner;
use super::{TaskError, session::Category};
use crate::{AiError, RecordTopic, SchoolAction, privacy};
use chrono::NaiveDate;
pub use planner::Planner;
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};

#[derive(Clone, Copy, Default, Debug, PartialEq, Eq)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "各宿主按已接通的业务能力独立装载工具"
)]
pub struct Catalog {
    pub guide: bool,
    pub controls: bool,
    pub memory: bool,
    pub planning: bool,
    pub school: bool,
    pub agenda: bool,
    pub records: bool,
    pub business: bool,
    pub files: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Command {
    Guide(crate::GuidePlan),
    Memory(MemoryOp, Box<Note>),
    Plan(Planner),
    Business(Box<Business>),
    Records(Vec<Record>),
}

/// 宿主只交还本机判定的完成状态。显示文案和回执中的个人字段留在本机。
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    Shown,
    Applied,
    Declined,
    Cancelled,
    Skipped,
    Handoff,
    Partial,
    Failed,
    Unknown,
}

impl Status {
    #[must_use]
    pub const fn summary(self) -> &'static str {
        match self {
            Self::Shown => "资料已在本机展示。",
            Self::Applied => "业务办理：已完成。",
            Self::Declined => "业务办理：已拒绝。",
            Self::Cancelled => "业务办理：已取消。",
            Self::Skipped => "业务办理：未执行。",
            Self::Handoff => "已转交本机处理，请以本机结果为准。",
            Self::Partial => "只完成了部分项目，请核对清单。",
            Self::Failed => "本次未能完成，请核对记录。",
            Self::Unknown => "结果未知，请先核对，勿重复提交。",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Record {
    pub topic: RecordTopic,
    pub page: Option<u16>,
    #[serde(rename = "only")]
    pub filter: Option<String>,
    pub extra: Option<String>,
    pub term: Option<String>,
    #[serde(default)]
    pub all_terms: bool,
    pub day: Option<NaiveDate>,
    pub period: Option<String>,
    pub row: Option<u16>,
    pub card: Option<u16>,
}

impl Record {
    pub(super) fn categories(&self) -> &'static [Category] {
        use Category as C;
        use RecordTopic as T;
        match self.topic {
            T::Grades => &[C::Grades],
            T::Boya | T::BoyaChosen | T::BoyaProgress => &[C::Boya],
            T::BoyaFit => &[C::Boya, C::Calendar, C::Agenda, C::Venues],
            T::Course | T::Signin | T::Evaluation | T::Classroom => &[C::Calendar],
            T::Spoc | T::Judge | T::JudgeAll => &[C::Assignments],
            T::Profile => &[C::Profile],
            T::Card => &[C::CardBalance],
            T::Mail => &[C::UnreadMail],
            T::Finance => &[C::Finance],
            T::Health => &[C::Health],
            T::Network | T::NetworkBalance | T::Traffic => &[C::Network],
            T::Loans | T::DueSoon | T::Overdue | T::LoanCount => &[C::Loans],
            T::Seats | T::Rooms | T::Hangzhou | T::Libraries | T::Venues | T::HangzhouVenues => {
                &[C::Venues]
            }
            T::Ihome | T::IhomePublic => &[C::Ihome],
            T::Notices => &[C::Notices],
            T::Exercise | T::ExerciseProgress => &[C::Exercise],
            T::CourseFiles
            | T::Drive
            | T::DriveTrash
            | T::DriveShares
            | T::CloudSpace
            | T::DriveRoots
            | T::PrintDocuments
            | T::PrintScans
            | T::PrintStations
            | T::PrintHistory
            | T::CopyHistory
            | T::ScanHistory => &[C::Files],
            // 上一轮只引用本机已经展示的卡片，不把卡片交给模型。
            T::Previous | T::PreviousDetail => &[],
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Business {
    pub operation: SchoolAction,
    pub target_ref: Option<String>,
    #[serde(default)]
    pub terms: Vec<String>,
    pub fields: Option<Vec<String>>,
    #[serde(default)]
    pub exclude: Vec<String>,
    pub day: Option<NaiveDate>,
    pub period: Option<String>,
    pub folder: Option<String>,
    pub destination: Option<String>,
    pub new_name: Option<String>,
    #[serde(default)]
    pub suggest: bool,
    #[serde(default)]
    pub preferred: Vec<String>,
    pub latest: Option<bool>,
}

use SchoolAction as S;
const GROUPS: &[(&str, &str, &[S])] = &[
    (
        "propose_booking",
        "图书馆座位、杭州场馆预约或取消已有预约。北京研讨室新预约请先用 search_venues 再用 propose_school_action。",
        &[
            S::SeatReserve,
            S::HangzhouReserve,
            S::BookingCancel,
            S::SeatCancel,
            S::HangzhouCancel,
            S::VenueCancel,
        ],
    ),
    (
        "propose_course",
        "博雅选退课和上下课、扫码签到、阳光打卡、评教。已指定课程时直接提议，课程全名用 name，本机自动查找并核实资格。扫码、照片和最终确认留给本人。",
        &[
            S::BykcSelect,
            S::BykcDeselect,
            S::BykcSignIn,
            S::BykcSignOut,
            S::ScanSignin,
            S::Ygdk,
            S::Evaluation,
        ],
    ),
    (
        "propose_ihome",
        "关注或支持校园诉求，或取消本人的关注、支持。",
        &[
            S::IhomeFollow,
            S::IhomeUnfollow,
            S::IhomeSupport,
            S::IhomeUnsupport,
        ],
    ),
    (
        "propose_files",
        "课件、课堂 PPT、SPOC 作业附件/提交、云盘文件与分享、云打印和扫描件。优先传查询返回的 target_ref；云盘操作用源目录 folder、目标目录 destination、改名 new_name，不传路径、口令或链接。",
        &[
            S::CourseDownload,
            S::ClassroomPptExport,
            S::SpocSubmit,
            S::SpocAttachmentDownload,
            S::SpocSubmissionDownload,
            S::BhpanDownload,
            S::BhpanPreview,
            S::BhpanUpload,
            S::BhpanCreateFolder,
            S::BhpanRename,
            S::BhpanMove,
            S::BhpanCopy,
            S::BhpanRecycle,
            S::BhpanRestore,
            S::BhpanDeleteForever,
            S::BhpanCreateShare,
            S::BhpanUpdateShare,
            S::BhpanCancelShare,
            S::BhpanSaveReceived,
            S::BhpanCopyLink,
            S::BhpanDownloadReceived,
            S::PrintUpload,
            S::ScanSave,
            S::PrintPreview,
            S::ScanPreview,
            S::PrintDelete,
            S::ScanDelete,
        ],
    ),
];
const FIELDS: &[&str] = &[
    "name",
    "number",
    "course",
    "author",
    "teacher",
    "category",
    "campus",
    "library",
    "floor",
    "area",
    "venue",
    "space",
    "seat",
    "location",
    "topic",
    "previous",
    "previousRow",
    "previousCard",
    "batchName",
    "batchAll",
    "assignment",
];

impl Catalog {
    pub const BASIC: Self = Self {
        guide: false,
        controls: false,
        memory: false,
        planning: false,
        school: true,
        agenda: true,
        records: false,
        business: false,
        files: false,
    };

    fn groups(self) -> impl Iterator<Item = &'static (&'static str, &'static str, &'static [S])> {
        GROUPS.iter().filter(move |(name, _, _)| {
            self.school
                && match *name {
                    "propose_files" => self.files,
                    _ => self.business,
                }
        })
    }
    pub(super) fn append(self, tools: &mut Vec<ToolDefinition>) -> Result<(), AiError> {
        self.planning_tools(tools)?;
        self.personal_tools(tools)?;
        let text = json!({"type":"string"});
        let texts = json!({"type":"array","items":text});
        let index = json!({"type":"integer","minimum":1});
        let day = json!({"type":"string","format":"date"});
        let flag = json!({"type":"boolean"});
        if self.records {
            let mut topic = schemars::schema_for!(RecordTopic).to_value();
            if let Some(values) = topic["enum"].as_array_mut() {
                values.retain(|value| {
                    !matches!(
                        value.as_str(),
                        Some(
                            "previous_detail"
                                | "loans"
                                | "due_soon"
                                | "overdue"
                                | "loan_count"
                                | "venues"
                                | "course"
                        )
                    )
                });
            }
            tools.push(ToolDefinition::new("query_records".try_into().map_err(|_|AiError::Configuration)?,"按主题查询校园资料并返回脱敏条目（可办理项附短引用 ref）。覆盖成绩、博雅（boya 可选、boya_fit 适配空闲）、校园卡余额、校园网、运动进度、公告、iHome、个人摘要、未读邮件、已有预约（rooms/hangzhou/seats）、图书馆余座、杭州场馆、财务、体测及云盘打印列表。查借阅用 query_loans，查北京研讨室用 search_venues，查课表/考试/忙闲用 query_calendar 或 query_agenda。",json!({"type":"object","properties":{"topic":topic,"page":index,"only":{"type":"string","description":"按名称或关键词筛选，不含书名号"},"extra":{"type":"string","description":"在 only 确定的目录、图书馆、场馆或课程内再按文件、楼层、场地或课节名称筛选"},"term":{"type":"string","description":"仅成绩、体测用的学期名称或代码"},"all_terms":{"type":"boolean","description":"仅成绩查询使用"},"day":day,"period":text,"card":index,"row":index},"required":["topic"],"additionalProperties":false})));
        }
        for (name, description, ops) in self.groups() {
            let mut fields = json!({"operation":{"type":"string","enum":ops}, "target_ref":{"type":"string","description":"优先填本轮 query_records 返回的短引用 ref"}, "terms":texts, "fields":{"type":"array","description":"与 terms 逐一对应；多个点名对象用多个 batchName，明确要求全部才用 batchAll（对应 terms 固定为 *），排除项填 exclude。","items":{"type":"string","enum":FIELDS}}, "exclude":texts});
            if *name == "propose_files" {
                fields["folder"] = text.clone();
                fields["destination"] = text.clone();
                fields["new_name"] = text.clone();
            }
            if matches!(*name, "propose_booking" | "propose_course") {
                fields["day"] = day.clone();
                fields["period"] = text.clone();
                fields["preferred"] = texts.clone();
                fields["latest"] = flag.clone();
                fields["suggest"] = flag.clone();
            }
            tools.push(ToolDefinition::new((*name).try_into().map_err(|_|AiError::Configuration)?,*description,json!({"type":"object","properties":fields,"required":["operation"],"additionalProperties":false})));
        }
        Ok(())
    }

    pub(super) fn decode(self, name: &str, args: &Value) -> Result<Option<Command>, TaskError> {
        if let Some(command) = self.personal(name, args)? {
            return Ok(Some(command));
        }
        if let Some(plan) = self.planner(name, args)? {
            return Ok(Some(plan));
        }
        if self.records && name == "query_records" {
            let item: Record =
                serde_json::from_value(args.clone()).map_err(|_| TaskError::InvalidCall)?;
            if item.topic == RecordTopic::PreviousDetail
                || item.page == Some(0)
                || item.card == Some(0)
                || item.row == Some(0)
                || item.all_terms && (item.term.is_some() || item.topic != RecordTopic::Grades)
            {
                return Err(TaskError::InvalidCall);
            }
            return Ok(Some(Command::Records(vec![item])));
        }
        let Some((_, _, allowed)) = self.groups().find(|(n, _, _)| name == *n) else {
            return Ok(None);
        };
        let cmd: Business =
            serde_json::from_value(args.clone()).map_err(|_| TaskError::InvalidCall)?;
        if !allowed.contains(&cmd.operation)
            || cmd.fields.as_ref().is_some_and(|fields| {
                fields.len() != cmd.terms.len()
                    || fields.iter().zip(&cmd.terms).any(|(field, term)| {
                        !FIELDS.contains(&field.as_str()) || field == "batchAll" && term != "*"
                    })
            })
        {
            return Err(TaskError::InvalidCall);
        }
        if let Some(reference) = cmd.target_ref.as_deref()
            && (reference.is_empty()
                || reference.len() > 16
                || !reference.as_bytes()[0].is_ascii_alphabetic()
                || !reference.bytes().all(|b| b.is_ascii_alphanumeric()))
        {
            return Err(TaskError::InvalidCall);
        }
        for term in cmd
            .terms
            .iter()
            .chain(&cmd.exclude)
            .chain(&cmd.preferred)
            .chain(&cmd.folder)
            .chain(&cmd.destination)
            .chain(&cmd.new_name)
            .chain(&cmd.period)
        {
            if term.trim().is_empty() || term.contains(['\n', '\r', '/', '\\']) {
                return Err(TaskError::InvalidCall);
            }
            privacy::check(term)?;
        }
        Ok(Some(Command::Business(Box::new(cmd))))
    }
}
