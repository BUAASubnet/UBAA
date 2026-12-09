//! 与网络客户端锁独立的本地业务缓存，不保存认证材料或写入资格。
mod cgyy;
pub use cgyy::{
    CachedCgyyDayInfo, CachedCgyyOrder, CachedCgyyOrdersPage, CachedCgyySlotStatus,
    CachedCgyySpaceAvailability,
};
mod bykc;
pub use bykc::{
    CachedBykcChosen, CachedBykcChosenCourse, CachedBykcCourse, CachedBykcCoursePage,
    CachedBykcSignDisplay, CachedBykcSignWindow, CachedBykcSupplement,
};
pub(crate) mod crypto;
pub(crate) mod files;
mod home;
pub(crate) use home::retain_ygdk_counts;
pub use home::{CachedSigninClass, CachedYgdkItem, CachedYgdkOverview};
mod store;
mod types;

pub use crypto::CacheKey;
pub use store::{
    CacheClearReport, CacheInvalidation, CacheInvalidationReport, CacheRecovery, CacheUsage,
    OfflineRepository,
};
pub(crate) use store::{ReadBatch, SharedReadRecovery};
pub use types::*;

#[cfg(test)]
mod tests;

#[cfg(test)]
mod cgyy_tests;

#[cfg(test)]
mod libbook_tests;

mod libbook;
pub use libbook::{CachedLibBookBooking, CachedLibBookBookingsPage, CachedLibBookSeat};

mod evaluation;
pub use evaluation::{CachedEvaluationCourse, CachedEvaluationCourses};

mod ygdk_records;
pub use ygdk_records::{CachedYgdkRecord, CachedYgdkRecordsPage, CachedYgdkRecordsSelection};

mod profile;
pub use profile::{CachedDisplayProfile, CachedMaskedProfile};

mod campus;
pub use campus::{CachedCampusItem, CachedCampusMetrics};

mod schedule;
pub use schedule::CachedSemesterSchedule;
pub(crate) use schedule::project_imported_schedule;

#[path = "academic/baseline.rs"]
mod grade_baseline;
pub(crate) use grade_baseline::valid_grade_baseline_term;
pub use grade_baseline::{CachedGradeScoreBaseline, CachedGradeScoreEntry, GradeBaselineDegree};
