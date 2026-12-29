//! 与网络客户端锁独立的本地业务缓存，不保存认证材料或写入资格。
mod cgyy;
pub use cgyy::{CachedCgyyOrder, CachedCgyyOrdersPage};
mod bykc;
pub use bykc::{CachedBykcChosen, CachedBykcChosenCourse, CachedBykcSignWindow};
pub(crate) mod crypto;
pub(crate) mod files;
mod home;
pub(crate) mod ygdk;
pub(crate) use home::retain_ygdk_counts;
pub use home::{CachedSigninClass, CachedYgdkItem, CachedYgdkOverview};
mod store;
mod types;

pub use crypto::CacheKey;
pub(crate) use store::ReadBatch;
pub use store::{CacheInvalidation, CacheInvalidationReport, CacheUsage, OfflineRepository};
pub use types::*;

#[cfg(test)]
mod tests;

#[cfg(test)]
mod cgyy_tests;

mod evaluation;
pub use evaluation::{CachedEvaluationCourse, CachedEvaluationCourses};

mod profile;
pub use profile::{CachedDisplayProfile, CachedMaskedProfile};

mod campus;
pub use campus::{CachedCampusItem, CachedCampusMetrics};

mod dormitory;
pub use dormitory::{
    CachedDormitoryMeter, CachedDormitoryMeters, CachedMeterSource, DORMITORY_METERS_TTL_SECS,
};

mod schedule;
pub use schedule::CachedSemesterSchedule;
pub(crate) use schedule::{parse_week_date, project_imported_schedule};

#[path = "academic/baseline.rs"]
mod grade_baseline;
pub(crate) use grade_baseline::valid_grade_baseline_term;
pub use grade_baseline::{CachedGradeScoreBaseline, CachedGradeScoreEntry, GradeBaselineDegree};
