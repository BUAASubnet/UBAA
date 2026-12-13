//! 仅供本机选座和排期的结构化偏好，不暴露记忆正文。
mod recall;
mod seating;
pub use recall::MemoryPlanner;
pub use seating::SeatPreference;
#[derive(Clone)]
pub(crate) struct StudyGoal {
    pub due_date: Option<String>,
    pub progress: Option<u8>,
}
