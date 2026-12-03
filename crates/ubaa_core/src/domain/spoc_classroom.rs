#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ClassroomStatus {
    Live,
    Replay,
    NoReplay,
    Upcoming,
    /// 两个上游状态的安全表示；无法导出的值记为 `invalid`。
    Other {
        sub_status: String,
        playback_status: String,
    },
}

#[derive(Debug)]
pub struct ClassroomCatalog {
    pub course_id: String,
    pub title: String,
    pub teachers: Vec<String>,
    pub term_name: String,
    pub sessions: Vec<ClassroomPeriod>,
}
#[derive(Debug)]
pub struct ClassroomPeriod {
    pub sub_id: String,
    pub title: String,
    pub week: Option<u32>,
    pub start_secs: i64,
    pub end_secs: i64,
    pub room: String,
    pub lecturer: String,
    pub status: ClassroomStatus,
    pub tencent_meeting: bool,
}
#[derive(Debug)]
pub struct ClassroomSession {
    pub title: String,
    pub start_secs: i64,
    pub end_secs: i64,
    pub status: ClassroomStatus,
    pub sources: Vec<PlaybackSource>,
}
#[derive(Debug, Clone, Copy, Eq, PartialEq)]
pub enum PlaybackKind {
    Teacher,
    Slides,
    Student,
}
pub struct PlaybackSource {
    pub kind: PlaybackKind,
    pub url: String,
    pub duration_secs: Option<u64>,
    pub time_offset_secs: Option<i64>,
    pub resource_guid: Option<String>,
}
impl std::fmt::Debug for PlaybackSource {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("PlaybackSource")
            .field("kind", &self.kind)
            .finish_non_exhaustive()
    }
}
#[derive(Debug)]
pub struct Transcript {
    pub segments: Vec<TranscriptSegment>,
}
#[derive(Debug)]
pub struct TranscriptSegment {
    pub begin_ms: u64,
    pub end_ms: u64,
    pub text: String,
}
#[derive(Debug, Default)]
pub struct ClassSummary {
    pub summary: Option<String>,
    pub keywords: Vec<String>,
    pub qa: Vec<ClassQuestion>,
    pub chapters: Vec<ClassChapter>,
}
#[derive(Debug, PartialEq, Eq, Hash, Clone)]
pub struct ClassQuestion {
    pub question: String,
    pub answer: String,
    pub start_ms: u64,
}
#[derive(Debug)]
pub struct ClassChapter {
    pub start_ms: u64,
    pub end_ms: u64,
    pub headline: String,
    pub summary: String,
}
#[derive(Debug)]
pub struct SlideTimeline {
    pub slides: Vec<ClassSlide>,
}
pub struct ClassSlide {
    pub offset_ms: u64,
    pub image_url: String,
    pub thumb_url: String,
}
impl std::fmt::Debug for ClassSlide {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("ClassSlide")
            .field("offset_ms", &self.offset_ms)
            .finish_non_exhaustive()
    }
}

/// 单张课堂 PPT 的下载与本地清洗分析结果。
#[derive(Debug, Clone, PartialEq, Eq)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "四项筛选标记相互正交，直接对应 UI 独立筛选开关"
)]
pub struct ClassroomSlideExportItem {
    pub index: u32,
    pub local_path: Option<String>,
    pub width: u32,
    pub height: u32,
    pub byte_len: u64,
    pub is_iclass_signin: bool,
    pub has_other_qr: bool,
    pub is_dark_blank: bool,
    pub duplicate_of_next: bool,
}

/// 批量拉取与本地清洗分析结果。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ClassroomSlideExportPlan {
    pub items: Vec<ClassroomSlideExportItem>,
    pub failed_count: u32,
}

/// 课堂 PPT 导出 PDF 的结果摘要。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ClassroomSlidePdfReceipt {
    pub page_count: u32,
    pub byte_len: u64,
}
