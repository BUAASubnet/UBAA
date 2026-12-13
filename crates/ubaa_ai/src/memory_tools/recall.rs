//! 将语义任务投影到本机主题。模型看不到标签索引，也不能提供记录标识。
use super::{
    PlanningMemory, StudyGoal,
    intent::{Evidence, concrete},
};
use crate::{AiError, GoalStatus, MemoryKind, PersonalMemories, tools::TurnGuard};
use schemars::JsonSchema;
use serde::Deserialize;
use std::collections::BTreeMap;
use ubaa_core::facade::SharedAccountGuard;

#[derive(Clone, Copy, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub(super) enum Scope {
    /// 学习时段由本机规划工具处理，不向模型返回记忆。
    Study,
    /// 需要选座建议或座位筛选。
    Seating,
    /// 仅针对用户本轮点明的具体主题。
    Topic,
}

#[derive(Clone, Copy, Deserialize, serde::Serialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct StudyWindow {
    #[schemars(range(max = 1439))]
    pub start_minute: u16,
    #[schemars(range(min = 1, max = 1440))]
    pub end_minute: u16,
}
impl StudyWindow {
    // 校园口语的“早＋小时”表示该整点开始的一节早课。只为明确排斥的单个时段补齐下界，
    // 不从日期、任意数字、一般早起经历或课程名称猜测学习习惯。
    fn avoided_morning(text: &str, scope: Option<Scope>) -> Option<Self> {
        let (before, hour) = text.rsplit_once('早')?;
        let opinion = before.strip_suffix("喜欢")?;
        let subject = opinion
            .strip_suffix('太')
            .unwrap_or(opinion)
            .strip_suffix('不')?;
        if subject.contains(['非', '不', '没']) {
            return None;
        }
        let mut chars = hour.chars();
        let value = chars.next()?;
        // 带活动名称的时间短语还须有学习语义，避免把地点描述当成排期约束。
        if let Some(next) = chars.next()
            && (!matches!(scope, Some(Scope::Study)) || next.is_numeric())
        {
            return None;
        }
        let hour = "六七八九".chars().position(|h| h == value).map_or_else(
            || value.to_digit(10).and_then(|n| u16::try_from(n).ok()),
            |i| u16::try_from(i + 6).ok(),
        )?;
        (6..=9).contains(&hour).then_some(Self {
            start_minute: (hour + 1) * 60,
            end_minute: 1440,
        })
    }
    pub fn valid(self) -> bool {
        self.start_minute < self.end_minute && self.end_minute <= 1440
    }
}

#[derive(Clone)]
pub struct MemoryPlanner {
    pub(super) account: SharedAccountGuard,
    pub(super) memories: PersonalMemories,
    pub(super) evidence: Evidence,
    pub(super) recall_scope: Option<(MemoryKind, String)>,
    pub(super) turn: Option<TurnGuard>,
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
        Self {
            memories,
            account,
            turn: None,
            recall_scope: None,
            evidence: Evidence {
                user: String::new(),
                reference: None,
            },
        }
    }
    // 宿主确认和模型请求期间不持有账号许可。确认回来后重新取得原代次的许可。
    pub(super) fn access<T>(
        &self,
        op: impl FnOnce(&PersonalMemories) -> Result<T, AiError>,
    ) -> Result<T, AiError> {
        if let Some(turn) = &self.turn {
            turn.check()?;
        }
        self.account
            .with_current(|| {
                if !self.memories.memory_enabled()? {
                    return Err(AiError::Cancelled);
                }
                op(&self.memories)
            })
            .map_err(|_| AiError::Cancelled)?
    }

    /// 仅限本轮已授权的本机学习规划。用户手动限定主题后不读取其他主题。
    /// # Errors
    /// 账号、接收方、开关或本轮已失效，或加密标签不可读。
    pub fn select(&self, subject: Option<&str>) -> Result<PlanningMemory, AiError> {
        let user = &self.evidence.user;
        let subject = subject.filter(|name| concrete(name) && user.contains(name));
        let mut local = self.for_courses(subject.into_iter())?;
        Ok(PlanningMemory {
            window: local.window,
            goal: subject.and_then(|name| local.courses.remove(name)?.goal),
        })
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
                if self
                    .recall_scope
                    .as_ref()
                    .is_some_and(|(k, name)| kind != *k || topic != name)
                {
                    return false;
                }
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

impl super::MemoryArgs {
    pub(super) fn study(
        &self,
        kind: MemoryKind,
        text: &str,
    ) -> Result<Option<crate::MemoryStudy>, AiError> {
        let mut study = crate::MemoryStudy::default();
        if kind == MemoryKind::Preference && matches!(self.scope, Some(Scope::Seating)) {
            return Ok(self.seat_preference.clone().map(|seat| crate::MemoryStudy {
                seating: Some(Box::new(seat)),
                ..Default::default()
            }));
        }
        if let Some(course) = &self.difficulty_course {
            if kind != MemoryKind::LearningExperience
                || self.study_window.is_some()
                || self.goal.is_some()
                || !concrete(course)
                || !text.contains(course)
                || !self
                    .topic
                    .as_deref()
                    .is_some_and(|name| text.contains(name))
            {
                return Err(AiError::Configuration);
            }
            study.course = Some(course.clone());
            study.difficulty = true;
            return Ok(Some(study));
        }
        let mut window = self.study_window;
        if kind == MemoryKind::Preference
            && let Some(minimum) =
                StudyWindow::avoided_morning(super::intent::sentence(text), self.scope)
        {
            // 保留用户提出的更窄范围。模型缺失时段或误填排除时段时，仍能避开早课。
            let mut available = window
                .filter(|w| w.valid() && w.end_minute > minimum.start_minute)
                .unwrap_or(minimum);
            available.start_minute = available.start_minute.max(minimum.start_minute);
            window = Some(available);
        }
        match (kind, window, self.goal.as_ref()) {
            (_, None, None) => return Ok(None),
            (MemoryKind::Preference, Some(window), None) if window.valid() => {
                study.study_window = Some((window.start_minute, window.end_minute));
            }
            (MemoryKind::Goal, None, Some(goal)) => {
                if goal
                    .due_date
                    .as_ref()
                    .is_some_and(|date| !text.contains(date))
                    || goal
                        .progress
                        .is_some_and(|p| !text.contains(&format!("{p}%")))
                {
                    return Err(AiError::Configuration);
                }
                study.due_date.clone_from(&goal.due_date);
                study.progress = goal.progress;
            }
            _ => return Err(AiError::Configuration),
        }
        Ok(Some(study))
    }
}
