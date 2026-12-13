use super::{BridgeAiError, BridgeAiTurn};
use flutter_rust_bridge::DartFnFuture;
use std::sync::Arc;
use ubaa_ai::{AiError, RecordState, RecordTool};

/// 不允许通过回调返回任意文本、业务参数或账号标识。
pub enum BridgeRecordState {
    Shown,
    Empty,
    Partial,
    Stale,
    Unavailable,
    NeedsSelection,
    Cancelled,
}
impl From<BridgeRecordState> for RecordState {
    fn from(state: BridgeRecordState) -> Self {
        match state {
            BridgeRecordState::Shown => Self::Shown,
            BridgeRecordState::Empty => Self::Empty,
            BridgeRecordState::Partial => Self::Partial,
            BridgeRecordState::Stale => Self::Stale,
            BridgeRecordState::Unavailable => Self::Unavailable,
            BridgeRecordState::NeedsSelection => Self::NeedsSelection,
            BridgeRecordState::Cancelled => Self::Cancelled,
        }
    }
}
pub enum BridgeRecordTopic {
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
pub struct BridgeRecordSpan {
    pub start: u16,
    pub end: u16,
}
pub struct BridgeRecordQuery {
    pub topic: BridgeRecordTopic,
    pub page: Option<u16>,
    pub filter: Option<BridgeRecordSpan>,
    pub term: Option<BridgeRecordSpan>,
    pub all_terms: Option<BridgeRecordSpan>,
    pub evidence: Option<BridgeRecordSpan>,
    pub extra: Option<BridgeRecordSpan>,
    pub day: Option<BridgeRecordSpan>,
    pub period: Option<BridgeRecordSpan>,
    pub row: Option<u16>,
    pub card: Option<u16>,
}
impl From<ubaa_ai::RecordQuery> for BridgeRecordQuery {
    fn from(q: ubaa_ai::RecordQuery) -> Self {
        let span = |s: ubaa_ai::RecordSpan| BridgeRecordSpan {
            start: s.start,
            end: s.end,
        };
        Self {
            topic: match q.topic {
                ubaa_ai::RecordTopic::Grades => BridgeRecordTopic::Grades,
                ubaa_ai::RecordTopic::Boya => BridgeRecordTopic::Boya,
                ubaa_ai::RecordTopic::BoyaChosen => BridgeRecordTopic::BoyaChosen,
                ubaa_ai::RecordTopic::BoyaProgress => BridgeRecordTopic::BoyaProgress,
                ubaa_ai::RecordTopic::Course => BridgeRecordTopic::Course,
                ubaa_ai::RecordTopic::Spoc => BridgeRecordTopic::Spoc,
                ubaa_ai::RecordTopic::Judge => BridgeRecordTopic::Judge,
                ubaa_ai::RecordTopic::JudgeAll => BridgeRecordTopic::JudgeAll,
                ubaa_ai::RecordTopic::Profile => BridgeRecordTopic::Profile,
                ubaa_ai::RecordTopic::Card => BridgeRecordTopic::Card,
                ubaa_ai::RecordTopic::Mail => BridgeRecordTopic::Mail,
                ubaa_ai::RecordTopic::Network => BridgeRecordTopic::Network,
                ubaa_ai::RecordTopic::Finance => BridgeRecordTopic::Finance,
                ubaa_ai::RecordTopic::Health => BridgeRecordTopic::Health,
                ubaa_ai::RecordTopic::Loans => BridgeRecordTopic::Loans,
                ubaa_ai::RecordTopic::Seats => BridgeRecordTopic::Seats,
                ubaa_ai::RecordTopic::Rooms => BridgeRecordTopic::Rooms,
                ubaa_ai::RecordTopic::Hangzhou => BridgeRecordTopic::Hangzhou,
                ubaa_ai::RecordTopic::Ihome => BridgeRecordTopic::Ihome,
                ubaa_ai::RecordTopic::IhomePublic => BridgeRecordTopic::IhomePublic,
                ubaa_ai::RecordTopic::Notices => BridgeRecordTopic::Notices,
                ubaa_ai::RecordTopic::Exercise => BridgeRecordTopic::Exercise,
                ubaa_ai::RecordTopic::Previous => BridgeRecordTopic::Previous,
                ubaa_ai::RecordTopic::BoyaFit => BridgeRecordTopic::BoyaFit,
                ubaa_ai::RecordTopic::Libraries => BridgeRecordTopic::Libraries,
                ubaa_ai::RecordTopic::Venues => BridgeRecordTopic::Venues,
                ubaa_ai::RecordTopic::HangzhouVenues => BridgeRecordTopic::HangzhouVenues,
                ubaa_ai::RecordTopic::CourseFiles => BridgeRecordTopic::CourseFiles,
                ubaa_ai::RecordTopic::Classroom => BridgeRecordTopic::Classroom,
                ubaa_ai::RecordTopic::Drive => BridgeRecordTopic::Drive,
                ubaa_ai::RecordTopic::DriveTrash => BridgeRecordTopic::DriveTrash,
                ubaa_ai::RecordTopic::DriveShares => BridgeRecordTopic::DriveShares,
                ubaa_ai::RecordTopic::PrintDocuments => BridgeRecordTopic::PrintDocuments,
                ubaa_ai::RecordTopic::PrintScans => BridgeRecordTopic::PrintScans,
                ubaa_ai::RecordTopic::PrintStations => BridgeRecordTopic::PrintStations,
                ubaa_ai::RecordTopic::PrintHistory => BridgeRecordTopic::PrintHistory,
                ubaa_ai::RecordTopic::CopyHistory => BridgeRecordTopic::CopyHistory,
                ubaa_ai::RecordTopic::ScanHistory => BridgeRecordTopic::ScanHistory,
                ubaa_ai::RecordTopic::Evaluation => BridgeRecordTopic::Evaluation,
                ubaa_ai::RecordTopic::Signin => BridgeRecordTopic::Signin,
                ubaa_ai::RecordTopic::NetworkBalance => BridgeRecordTopic::NetworkBalance,
                ubaa_ai::RecordTopic::Traffic => BridgeRecordTopic::Traffic,
                ubaa_ai::RecordTopic::DueSoon => BridgeRecordTopic::DueSoon,
                ubaa_ai::RecordTopic::Overdue => BridgeRecordTopic::Overdue,
                ubaa_ai::RecordTopic::PreviousDetail => BridgeRecordTopic::PreviousDetail,
                ubaa_ai::RecordTopic::LoanCount => BridgeRecordTopic::LoanCount,
                ubaa_ai::RecordTopic::CloudSpace => BridgeRecordTopic::CloudSpace,
                ubaa_ai::RecordTopic::ExerciseProgress => BridgeRecordTopic::ExerciseProgress,
                ubaa_ai::RecordTopic::DriveRoots => BridgeRecordTopic::DriveRoots,
            },
            page: q.page,
            filter: q.filter.map(span),
            term: q.term.map(span),
            all_terms: q.all_terms.map(span),
            evidence: q.evidence.map(span),
            extra: q.extra.map(span),
            day: q.day.map(span),
            period: q.period.map(span),
            row: q.row,
            card: q.card,
        }
    }
}
impl BridgeAiTurn {
    /// 绑定自动或本机预选读取。宿主独立核验账号，只在本机交付卡片。
    /// # Errors
    /// 账号代次失效或请求已取消。
    pub fn bind_record(
        &self,
        selected: bool,
        read: impl Fn(Option<BridgeRecordQuery>) -> DartFnFuture<BridgeRecordState>
        + Send
        + Sync
        + 'static,
    ) -> Result<(), BridgeAiError> {
        self.guard.check().map_err(|_| AiError::Cancelled)?;
        let read = Arc::new(read);
        let cancelled = self.cancelled.clone();
        *self.record.lock().map_err(|_| AiError::Cancelled)? = Some(RecordTool::new(
            self.guard.clone(),
            selected,
            move |query| {
                let read = read.clone();
                let stop = cancelled.clone();
                async move {
                    if *stop.borrow() {
                        return RecordState::Cancelled;
                    }
                    let result = read(query.map(Into::into)).await;
                    if *stop.borrow() {
                        RecordState::Cancelled
                    } else {
                        result.into()
                    }
                }
            },
        ));
        Ok(())
    }
}
