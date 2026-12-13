//! 资料与应用操作的结构化参数。
mod guide_commands;
pub use guide_commands::GuideCommand;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum RecordTopic {
    Grades,
    Boya,
    BoyaChosen,
    BoyaProgress,
    Course,
    Spoc,
    Judge,
    JudgeAll,
    Profile,
    Card,
    Mail,
    Network,
    Finance,
    Health,
    Loans,
    Seats,
    Rooms,
    Hangzhou,
    Ihome,
    IhomePublic,
    Notices,
    Exercise,
    Previous,
    BoyaFit,
    Libraries,
    Venues,
    HangzhouVenues,
    CourseFiles,
    Classroom,
    Drive,
    DriveTrash,
    DriveShares,
    PrintDocuments,
    PrintScans,
    PrintStations,
    PrintHistory,
    CopyHistory,
    ScanHistory,
    Evaluation,
    Signin,
    NetworkBalance,
    Traffic,
    DueSoon,
    Overdue,
    PreviousDetail,
    LoanCount,
    CloudSpace,
    ExerciseProgress,
    DriveRoots,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum RecordState {
    Shown,
    Empty,
    Partial,
    Stale,
    Unavailable,
    NeedsSelection,
    Cancelled,
}
#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct GuidePlan {
    pub command: GuideCommand,
    pub section: Option<u8>,
    pub course: Option<String>,
    pub session: Option<String>,
    pub from: Option<String>,
    pub through: Option<String>,
    pub include_completed: Option<bool>,
}
