//! 路线专属功能状态的聚合入口.

use crate::domain::CampusArea;
pub(crate) use crate::domain::StudentKind;
use crate::features::repair::read::RepairState;
use crate::time::RealTimestamp;
use std::time::Duration;

mod ihome;
pub(crate) use ihome::IhomeState;
mod cache;
mod classroom;
mod credentials;
pub(crate) use credentials::CredentialState;

pub(crate) use cache::{AssignmentList, JudgeState};
#[cfg(test)]
use cache::{JUDGE_ASSIGNMENT_CACHE_LIMIT, JUDGE_DETAIL_CACHE_LIMIT};
pub(crate) use classroom::ClassroomState;
#[cfg(test)]
pub(crate) use credentials::StoreCredentialHook;
pub(crate) use credentials::{
    BykcCredential, BykcState, CgyyState, DormitoryCredential, FinanceCredential,
    LibBookCredential, LibBookState, SigninCredential, SigninState, SpocCredential, SpocState,
    YgdkCredential, YgdkState,
};

#[derive(Debug, Default)]
struct ByxtPortalState {
    // 清除租约时保留最后分配的编号，防止迟到的 401 撤销新租约。
    token: u64,
    verified: Option<(u64, uuid::Uuid, RealTimestamp)>,
}

/// 仅由一条路线/一个客户端的运行时和读取工作线程共享的状态。
#[derive(Debug, Default)]
pub(crate) struct RouteFeatureState {
    lifecycle_generation: std::sync::Mutex<u64>,
    pub(crate) academic_identity: std::sync::Mutex<Option<(u64, StudentKind, Option<i64>)>>,
    pub(crate) academic_identity_read: tokio::sync::Mutex<()>,
    pub(crate) byxt_gate: tokio::sync::Mutex<()>,
    byxt_portal_verified: std::sync::Mutex<ByxtPortalState>,
    pub(crate) detected_campus: std::sync::Mutex<Option<(u64, CampusArea, Option<i64>)>>,
    pub(crate) bykc: BykcState,
    pub(crate) bykc_semester: std::sync::Mutex<Option<(u64, String, String)>>,
    pub(crate) cgyy: CgyyState,
    /// 杭州校区空间预约（hzsm）的业务令牌；与北京研讨室令牌分开保存。
    pub(crate) hz_cgyy: CgyyState,
    pub(crate) libbook: LibBookState,
    pub(crate) classroom: ClassroomState,
    pub(crate) signin: SigninState,
    pub(crate) spoc: SpocState,
    pub(crate) judge: JudgeState,
    pub(crate) ygdk: YgdkState,
    pub(crate) ihome: IhomeState,
    pub(crate) finance: CredentialState<FinanceCredential>,
    repair: std::sync::Mutex<RepairState>,
    pub(crate) meter_catalogs: crate::features::dormitory::MeterCatalogs,
    pub(crate) dormitory: CredentialState<DormitoryCredential>,
}

impl RouteFeatureState {
    pub(crate) fn repair(&self) -> std::sync::MutexGuard<'_, RepairState> {
        self.repair
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    pub(crate) fn lifecycle_generation(&self) -> u64 {
        *self.lifecycle_lock()
    }

    fn byxt_portal(&self) -> std::sync::MutexGuard<'_, ByxtPortalState> {
        self.byxt_portal_verified
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    pub(crate) fn verified_byxt_portal_token(
        &self,
        auth_gen: uuid::Uuid,
        now: RealTimestamp,
        ttl: Duration,
    ) -> Option<u64> {
        let generation = self.lifecycle_lock();
        let portal = self.byxt_portal();
        let (lifecycle, auth, at) = portal.verified?;
        (lifecycle == *generation && auth == auth_gen && !at.is_expired_at(now, ttl))
            .then_some(portal.token)
    }

    pub(crate) fn mark_byxt_portal_verified(
        &self,
        auth_gen: uuid::Uuid,
        now: RealTimestamp,
    ) -> u64 {
        let generation = self.lifecycle_lock();
        let mut portal = self.byxt_portal();
        portal.token += 1;
        portal.verified = Some((*generation, auth_gen, now));
        portal.token
    }

    pub(crate) fn invalidate_byxt_portal_verified(&self, expected_token: u64) {
        let mut portal = self.byxt_portal();
        if portal.token == expected_token {
            portal.verified = None;
        }
    }

    pub(crate) fn cached_academic_identity(&self) -> Option<StudentKind> {
        let generation = self.lifecycle_lock();
        self.academic_identity
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .filter(|(stored, _, _)| *stored == *generation)
            .map(|(_, kind, _)| kind)
    }
    pub(crate) fn cached_academic_identity_with_lease(
        &self,
        now: i64,
        ttl: i64,
    ) -> Option<(StudentKind, Option<i64>)> {
        let generation = self.lifecycle_lock();
        let mut slot = self
            .academic_identity
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let (stored, kind, issued_at) = (*slot)?;
        if stored != *generation {
            return None;
        }
        if issued_at.is_some_and(|saved| saved > now || now.saturating_sub(saved) > ttl) {
            *slot = None;
            return None;
        }
        Some((kind, issued_at))
    }
    pub(crate) fn seed_academic_identity(&self, kind: Option<StudentKind>) {
        self.seed_academic_identity_at(kind, None);
    }
    pub(crate) fn seed_academic_identity_at(
        &self,
        kind: Option<StudentKind>,
        issued_at: Option<i64>,
    ) {
        let generation = self.lifecycle_lock();
        *self
            .academic_identity
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) =
            kind.map(|kind| (*generation, kind, issued_at));
    }
    pub(crate) fn cached_detected_campus(&self) -> Option<CampusArea> {
        let generation = self.lifecycle_lock();
        self.detected_campus
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .filter(|(stored, _, _)| *stored == *generation)
            .map(|(_, area, _)| area)
    }
    pub(crate) fn cached_detected_campus_with_lease(
        &self,
        now: i64,
        ttl: i64,
    ) -> Option<(CampusArea, Option<i64>)> {
        let generation = self.lifecycle_lock();
        let mut slot = self
            .detected_campus
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let (stored, area, issued_at) = (*slot)?;
        if stored != *generation {
            return None;
        }
        if issued_at.is_some_and(|saved| saved > now || now.saturating_sub(saved) > ttl) {
            *slot = None;
            return None;
        }
        Some((area, issued_at))
    }
    pub(crate) fn seed_detected_campus(&self, area: Option<CampusArea>) {
        self.seed_detected_campus_at(area, None);
    }
    pub(crate) fn seed_detected_campus_at(&self, area: Option<CampusArea>, issued_at: Option<i64>) {
        let generation = self.lifecycle_lock();
        *self
            .detected_campus
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) =
            area.map(|area| (*generation, area, issued_at));
    }
    pub(crate) fn cached_bykc_semester(&self) -> Option<(String, String)> {
        let generation = self.lifecycle_lock();
        self.bykc_semester
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .as_ref()
            .filter(|(stored, _, _)| *stored == *generation)
            .map(|(_, start, end)| (start.clone(), end.clone()))
    }
    pub(crate) fn seed_bykc_semester(&self, start: String, end: String) {
        let generation = self.lifecycle_lock();
        *self
            .bykc_semester
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some((*generation, start, end));
    }
    pub(crate) fn clear(&self) {
        self.clear_locked(&mut self.lifecycle_lock());
    }
    fn lifecycle_lock(&self) -> std::sync::MutexGuard<'_, u64> {
        self.lifecycle_generation
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
    // 先取路线生命周期锁，再取业务私有同步锁；清理期间不等待网络或异步锁。
    // 代次快照也取生命周期锁，避免新读取组在业务清理尚未完成时捕获新代次。
    fn clear_locked(&self, generation: &mut std::sync::MutexGuard<'_, u64>) {
        **generation = generation.wrapping_add(1);
        self.byxt_portal().verified = None;
        *self
            .academic_identity
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        *self
            .detected_campus
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        self.bykc.clear();
        *self
            .bykc_semester
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        self.cgyy.clear();
        self.hz_cgyy.clear();
        self.libbook.clear();
        self.classroom.clear();
        self.signin.clear();
        self.spoc.clear();
        self.judge.clear();
        self.ygdk.clear();
        self.ihome.clear();
        self.finance.clear();
        self.dormitory.clear();
        self.meter_catalogs.clear();
        self.repair().clear();
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;
    use std::thread;
    use std::time::{Duration, Instant};

    use crate::domain::{
        Assignment, CampusArea, Course, JudgeAssignmentDetail, JudgeSubmissionStatus,
    };
    use crate::time::RealTimestamp;

    use super::{
        AssignmentList, BykcCredential, BykcState, DormitoryCredential, JudgeState,
        RouteFeatureState, SigninCredential, SigninState, StoreCredentialHook, YgdkCredential,
        YgdkState,
    };

    #[test]
    fn 本科门户租约随认证代次和路线清理失效且计入休眠() {
        let state = RouteFeatureState::default();
        let auth = uuid::Uuid::new_v4();
        let mono = Instant::now();
        let wall = std::time::SystemTime::now();
        let now = RealTimestamp::from_parts(mono, wall);
        let ttl = Duration::from_mins(5);
        let token = state.mark_byxt_portal_verified(auth, now);
        assert_eq!(
            state.verified_byxt_portal_token(auth, now, ttl),
            Some(token)
        );
        assert_eq!(
            state.verified_byxt_portal_token(uuid::Uuid::new_v4(), now, ttl),
            None
        );
        assert_eq!(
            state.verified_byxt_portal_token(
                auth,
                RealTimestamp::from_parts(mono, wall + ttl),
                ttl
            ),
            None
        );
        state.clear();
        assert_eq!(state.verified_byxt_portal_token(auth, now, ttl), None);
        let next = state.mark_byxt_portal_verified(auth, now);
        assert!(next > token);
        state.invalidate_byxt_portal_verified(token);
        assert_eq!(state.verified_byxt_portal_token(auth, now, ttl), Some(next));
    }

    #[test]
    fn 校区检测结果在清理后重新绑定路线代次() {
        let state = RouteFeatureState::default();
        let generation = state.lifecycle_generation();
        state.seed_detected_campus(Some(CampusArea::Hangzhou));
        assert_eq!(state.cached_detected_campus(), Some(CampusArea::Hangzhou));
        state.clear();
        assert_eq!(state.cached_detected_campus(), None);
        state.seed_detected_campus(Some(CampusArea::Beijing));
        assert_ne!(generation, state.lifecycle_generation());
        assert_eq!(state.cached_detected_campus(), Some(CampusArea::Beijing));
    }

    #[test]
    fn 聚合路线状态调试输出不泄露业务令牌() {
        let state = RouteFeatureState::default();
        assert!(
            state
                .cgyy
                .store_credential(state.cgyy.generation(), "cgyy-state-secret-token".into())
        );
        assert!(state.ygdk.store_credential(
            state.ygdk.generation(),
            YgdkCredential {
                uid: 42,
                token: "ygdk-state-secret-token".into(),
            }
        ));
        assert!(state.dormitory.store_credential(
            state.dormitory.generation(),
            DormitoryCredential {
                username: "dormitory-state-secret-user".into(),
                token: crate::domain::SecretValue::new("dormitory-state-secret-token"),
            },
        ));

        let rendered = format!("{state:?}");
        assert!(!rendered.contains("cgyy-state-secret-token"));
        assert!(!rendered.contains("ygdk-state-secret-token"));
        assert!(!rendered.contains("dormitory-state-secret-user"));
        assert!(!rendered.contains("dormitory-state-secret-token"));
    }

    #[test]
    fn 清除不能让旧签到凭据越过失效代数回写() {
        let state = Arc::new(SigninState::default());
        let hook = Arc::new(StoreCredentialHook::default());
        state.set_store_hook(Arc::clone(&hook));
        let generation = state.generation();

        let writer_state = Arc::clone(&state);
        let writer = thread::spawn(move || {
            writer_state.store_credential(
                generation,
                SigninCredential {
                    user_id: "test-user".into(),
                    session_id: "stale-session".into(),
                },
            )
        });

        hook.wait_until_paused();
        let clearer_state = Arc::clone(&state);
        let clearer = thread::spawn(move || clearer_state.clear());
        while state.generation() == generation {
            thread::yield_now();
        }
        hook.release();

        assert!(writer.join().unwrap());
        clearer.join().unwrap();
        assert!(state.credential().is_none());
    }

    #[test]
    fn 清除不能让旧阳光打卡登录重新写入凭据() {
        let state = Arc::new(YgdkState::default());
        let hook = Arc::new(StoreCredentialHook::default());
        state.set_store_hook(Arc::clone(&hook));

        let writer_state = Arc::clone(&state);
        let writer = thread::spawn(move || {
            let generation = writer_state.generation();
            writer_state.store_credential(
                generation,
                YgdkCredential {
                    uid: 42,
                    token: "旧登录返回的测试令牌".into(),
                },
            );
        });

        hook.wait_until_paused();
        state.clear();
        hook.release();
        writer.join().unwrap();

        assert!(state.credential().is_none());
    }

    #[test]
    fn 博雅凭据仅驻留路线状态且调试输出脱敏() {
        let state = BykcState::default();
        assert!(state.store_credential(
            state.generation(),
            BykcCredential {
                token: "仅用于测试的令牌".to_owned(),
            }
        ));
        let credential = state.credential().unwrap();
        assert_eq!(credential.token, "仅用于测试的令牌");
        assert!(!format!("{credential:?}").contains("仅用于测试的令牌"));

        state.clear();
        assert!(state.credential().is_none());
    }

    #[test]
    fn judge_cache_prunes_expired_entries_and_does_not_store_empty_lists() {
        let state = JudgeState::default();
        let generation = state.generation();
        let mono = Instant::now();
        let wall = std::time::SystemTime::now();
        let stored_at = RealTimestamp::from_parts(mono, wall);
        let now = RealTimestamp::from_parts(
            mono + Duration::from_millis(100),
            wall + Duration::from_mins(5),
        );
        let course = Course {
            course_id: "1".into(),
            course_name: "Course".into(),
        };
        let assignment = Assignment {
            assignment_id: "101".into(),
            course_id: "1".into(),
            course_name: "Course".into(),
            title: "Assignment".into(),
        };
        let detail = JudgeAssignmentDetail {
            course_id: "1".into(),
            course_name: "Course".into(),
            assignment_id: "101".into(),
            title: "Assignment".into(),
            start_time: None,
            due_time: None,
            max_score: None,
            my_score: None,
            total_problems: 0,
            submitted_count: 0,
            submission_status: JudgeSubmissionStatus::Unknown,
            submission_status_text: "未知状态".into(),
            problems: Vec::new(),
            content_plain_text: None,
        };

        assert!(state.store_courses(generation, vec![course], stored_at));
        assert!(state.store_assignments(
            generation,
            "1",
            AssignmentList {
                assignments: vec![assignment],
                raw_anchor_count: 3,
            },
            stored_at,
        ));
        assert!(state.store_detail(generation, "1", "101", detail, stored_at));

        assert!(
            state
                .courses(generation, now, Duration::from_mins(5))
                .is_none()
        );
        assert!(
            state
                .assignments(generation, "1", now, Duration::from_mins(5))
                .is_none()
        );
        assert!(
            state
                .detail(generation, "1", "101", now, Duration::from_mins(2))
                .is_none()
        );
        assert_eq!(state.cache_counts(), (0, 0, 0));

        assert!(state.store_assignments(
            generation,
            "1",
            AssignmentList {
                assignments: Vec::new(),
                raw_anchor_count: 2,
            },
            now,
        ));
        assert!(
            state
                .assignments(generation, "1", now, Duration::from_mins(5))
                .is_none()
        );
    }

    #[test]
    fn judge_cache_is_bounded_and_clear_removes_every_entry() {
        let state = JudgeState::default();
        let generation = state.generation();
        let now = RealTimestamp::now();
        for index in 0..=super::JUDGE_ASSIGNMENT_CACHE_LIMIT {
            let course_id = index.to_string();
            assert!(state.store_assignments(
                generation,
                &course_id,
                AssignmentList {
                    assignments: vec![Assignment {
                        assignment_id: "1".into(),
                        course_id: course_id.clone(),
                        course_name: "Course".into(),
                        title: "Assignment".into(),
                    }],
                    raw_anchor_count: 1,
                },
                now,
            ));
        }
        for index in 0..=super::JUDGE_DETAIL_CACHE_LIMIT {
            let assignment_id = index.to_string();
            assert!(state.store_detail(
                generation,
                "1",
                &assignment_id,
                JudgeAssignmentDetail {
                    course_id: "1".into(),
                    course_name: "Course".into(),
                    assignment_id: assignment_id.clone(),
                    title: "Assignment".into(),
                    start_time: None,
                    due_time: None,
                    max_score: None,
                    my_score: None,
                    total_problems: 0,
                    submitted_count: 0,
                    submission_status: JudgeSubmissionStatus::Unknown,
                    submission_status_text: "未知状态".into(),
                    problems: Vec::new(),
                    content_plain_text: None,
                },
                now,
            ));
        }

        let (_, assignments, details) = state.cache_counts();
        assert_eq!(assignments, super::JUDGE_ASSIGNMENT_CACHE_LIMIT);
        assert_eq!(details, super::JUDGE_DETAIL_CACHE_LIMIT);

        state.clear();
        assert_eq!(state.cache_counts(), (0, 0, 0));
        assert_ne!(state.generation(), generation);
        assert!(!state.store_assignments(
            generation,
            "stale",
            AssignmentList {
                assignments: Vec::new(),
                raw_anchor_count: 0,
            },
            now,
        ));
    }

    #[test]
    fn invalidated_judge_generation_cannot_repopulate_any_cache() {
        let state = JudgeState::default();
        let generation = state.generation();
        let now = RealTimestamp::now();
        state.clear();

        assert!(!state.store_courses(
            generation,
            vec![Course {
                course_id: "1".into(),
                course_name: "Stale Course".into(),
            }],
            now,
        ));
        assert!(!state.store_assignments(
            generation,
            "1",
            AssignmentList {
                assignments: vec![Assignment {
                    assignment_id: "101".into(),
                    course_id: "1".into(),
                    course_name: "Stale Course".into(),
                    title: "Stale Assignment".into(),
                }],
                raw_anchor_count: 1,
            },
            now,
        ));
        assert_eq!(state.cache_counts(), (0, 0, 0));
    }
}
