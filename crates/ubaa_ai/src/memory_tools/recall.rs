use super::StudyGoal;
use crate::{AiError, GoalStatus, MemoryKind, PersonalMemories};
use std::collections::BTreeMap;
use ubaa_core::facade::SharedAccountGuard;
#[derive(Clone)]
pub struct MemoryPlanner {
    pub(super) account: SharedAccountGuard,
    pub(super) memories: PersonalMemories,
}
#[derive(Default)]
pub(crate) struct CourseMemory {
    pub goal: Option<StudyGoal>,
    pub difficulty: bool,
}

#[derive(Default)]
pub(crate) struct LocalPlan<'a> {
    pub window: Option<(u16, u16)>,
    pub courses: BTreeMap<&'a str, CourseMemory>,
}

impl MemoryPlanner {
    pub(crate) fn local(memories: PersonalMemories, account: SharedAccountGuard) -> Self {
        Self { account, memories }
    }
    fn access<T>(
        &self,
        op: impl FnOnce(&PersonalMemories) -> Result<T, AiError>,
    ) -> Result<T, AiError> {
        self.account
            .with_current(|| {
                if !self.memories.memory_enabled()? {
                    return Err(AiError::Cancelled);
                }
                op(&self.memories)
            })
            .map_err(|_| AiError::Cancelled)?
    }
    /// 只匹配本机课表与考试投影，既不解密正文，也不向模型提供课程对应的标签。
    pub(crate) fn for_courses<'a>(
        &self,
        names: impl Iterator<Item = &'a str>,
    ) -> Result<LocalPlan<'a>, AiError> {
        self.access(|db| {
            let mut result = LocalPlan {
                window: None,
                courses: names.map(|name| (name, CourseMemory::default())).collect(),
            };
            db.visit_study_labels(|kind, topic, _, study| {
                let Some(study) = study else { return false };
                match kind {
                    MemoryKind::Preference => {
                        result.window = result.window.or(study.study_window);
                    }
                    MemoryKind::Goal => {
                        if !matches!(
                            study.status,
                            Some(GoalStatus::Completed | GoalStatus::Paused)
                        ) && let Some(item) = result.courses.get_mut(topic)
                        {
                            item.goal.get_or_insert(StudyGoal {
                                due_date: study.due_date,
                                progress: study.progress,
                            });
                        }
                    }
                    MemoryKind::LearningExperience => {
                        if study.difficulty
                            && let Some(item) = study
                                .course
                                .as_deref()
                                .and_then(|name| result.courses.get_mut(name))
                        {
                            item.difficulty = true;
                        }
                    }
                }
                result.window.is_some() && result.courses.is_empty()
            })?;
            Ok(result)
        })
    }
}
