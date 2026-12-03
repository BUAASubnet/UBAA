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

/// 课堂 PPT 下载、清洗与打包 PDF 的当前阶段。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ClassroomSlideExportPhase {
    Preparing,
    Downloading,
    Analyzing,
    GeneratingPdf,
    WritingPdf,
    Completed,
    Failed,
}

/// 课堂 PPT 导出实时进度快照。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ClassroomSlideExportProgress {
    pub phase: ClassroomSlideExportPhase,
    pub completed: u32,
    pub total: u32,
}

/// 课堂 PPT 导出过程中的线程安全进度与取消控制柄。
#[derive(Clone, Debug)]
pub struct ClassroomSlideExportControl {
    progress: std::sync::Arc<std::sync::Mutex<ClassroomSlideExportProgress>>,
    cancelled: std::sync::Arc<std::sync::atomic::AtomicBool>,
}

impl Default for ClassroomSlideExportControl {
    fn default() -> Self {
        Self {
            progress: std::sync::Arc::new(std::sync::Mutex::new(ClassroomSlideExportProgress {
                phase: ClassroomSlideExportPhase::Preparing,
                completed: 0,
                total: 0,
            })),
            cancelled: std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false)),
        }
    }
}

impl ClassroomSlideExportControl {
    /// 创建处于初始准备阶段的导出控制柄。
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// 读取当前导出阶段与完成数量。
    #[must_use]
    pub fn progress(&self) -> ClassroomSlideExportProgress {
        *self
            .progress
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// 请求中止正在进行的 PPT 下载、分析或 PDF 生成。
    pub fn cancel(&self) {
        self.cancelled
            .store(true, std::sync::atomic::Ordering::Release);
    }

    /// 检查是否已请求取消。
    #[must_use]
    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(std::sync::atomic::Ordering::Acquire)
    }

    pub(crate) fn set_stage(&self, phase: ClassroomSlideExportPhase, completed: u32, total: u32) {
        let mut guard = self
            .progress
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        guard.phase = phase;
        guard.completed = completed.min(total);
        guard.total = total;
    }

    pub(crate) fn increment_completed(&self) {
        let mut guard = self
            .progress
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if guard.completed < guard.total {
            guard.completed = guard.completed.saturating_add(1);
        }
    }
}
