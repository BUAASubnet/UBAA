//! 本机个人记忆。普通历史和临时对话都不需要打开此句柄。
use super::{
    BridgeAiError, BridgeSharedAccount,
    history::{BridgeAiHistory, task},
};
use ubaa_ai::{
    AiError, GoalStatus, MemoryKind, MemorySource, MemoryStudy, PersonalMemories, PersonalMemory,
    SeatPreference,
};
use ubaa_core::facade::SharedAccountGuard;
use zeroize::Zeroizing;

#[derive(Clone, Copy)]
pub enum BridgeAiMemoryKind {
    Preference,
    Goal,
    LearningExperience,
}

impl From<BridgeAiMemoryKind> for MemoryKind {
    fn from(value: BridgeAiMemoryKind) -> Self {
        match value {
            BridgeAiMemoryKind::Preference => Self::Preference,
            BridgeAiMemoryKind::Goal => Self::Goal,
            BridgeAiMemoryKind::LearningExperience => Self::LearningExperience,
        }
    }
}

#[derive(Clone, Copy)]
pub enum BridgeAiGoalStatus {
    Active,
    Paused,
    Completed,
}

/// 仅在本机对满足本轮条件的图书馆座位排序。字段缺失时不猜测。
pub struct BridgeAiSeatPreference {
    pub library: Option<String>,
    pub floor: Option<String>,
    pub area: Option<String>,
    pub name: Option<String>,
    pub seat: Option<String>,
}

impl From<SeatPreference> for BridgeAiSeatPreference {
    fn from(item: SeatPreference) -> Self {
        Self {
            library: item.library,
            floor: item.floor,
            area: item.area,
            name: item.name,
            seat: item.seat,
        }
    }
}
impl From<BridgeAiSeatPreference> for SeatPreference {
    fn from(item: BridgeAiSeatPreference) -> Self {
        Self {
            library: item.library,
            floor: item.floor,
            area: item.area,
            name: item.name,
            seat: item.seat,
        }
    }
}

pub struct BridgeAiMemoryStudy {
    pub study_window: Option<(u16, u16)>,
    pub seating: Option<BridgeAiSeatPreference>,
    pub difficulty: bool,
    pub due_date: Option<String>,
    pub progress: Option<u8>,
    pub status: Option<BridgeAiGoalStatus>,
    pub follow_up: bool,
    pub course: Option<String>,
    pub term: Option<String>,
    pub favorite: bool,
}

impl From<BridgeAiMemoryStudy> for MemoryStudy {
    fn from(value: BridgeAiMemoryStudy) -> Self {
        Self {
            study_window: value.study_window,
            seating: value.seating.map(|v| Box::new(v.into())),
            difficulty: value.difficulty,
            due_date: value.due_date,
            progress: value.progress,
            status: value.status.map(|status| match status {
                BridgeAiGoalStatus::Active => GoalStatus::Active,
                BridgeAiGoalStatus::Paused => GoalStatus::Paused,
                BridgeAiGoalStatus::Completed => GoalStatus::Completed,
            }),
            follow_up: value.follow_up,
            course: value.course,
            term: value.term,
            favorite: value.favorite,
        }
    }
}

impl From<MemoryStudy> for BridgeAiMemoryStudy {
    fn from(value: MemoryStudy) -> Self {
        Self {
            study_window: value.study_window,
            seating: value.seating.map(|v| (*v).into()),
            difficulty: value.difficulty,
            due_date: value.due_date,
            progress: value.progress,
            status: value.status.map(|status| match status {
                GoalStatus::Active => BridgeAiGoalStatus::Active,
                GoalStatus::Paused => BridgeAiGoalStatus::Paused,
                GoalStatus::Completed => BridgeAiGoalStatus::Completed,
            }),
            follow_up: value.follow_up,
            course: value.course,
            term: value.term,
            favorite: value.favorite,
        }
    }
}

pub struct BridgeAiMemory {
    pub id: String,
    pub kind: BridgeAiMemoryKind,
    pub topic: String,
    pub text: String,
    pub inferred: bool,
    pub study: Option<BridgeAiMemoryStudy>,
    pub updated_at_ms: i64,
}

impl From<PersonalMemory> for BridgeAiMemory {
    fn from(item: PersonalMemory) -> Self {
        Self {
            id: item.id,
            kind: item.kind.into(),
            topic: item.topic,
            text: item.text,
            study: item.study.map(Into::into),
            inferred: matches!(item.source, MemorySource::Inferred { .. }),
            updated_at_ms: item.updated_at_ms,
        }
    }
}

pub struct BridgeAiMemorySnapshot {
    pub enabled: bool,
    pub items: Vec<BridgeAiMemory>,
}

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAiMemories {
    pub(super) inner: PersonalMemories,
    pub(super) guard: SharedAccountGuard,
}

impl BridgeAiMemories {
    /// 从本账号的缓存密钥派生记忆密钥，固定签发时的账号代次。
    /// # Errors
    /// 账号失效、密钥无效或数据库不可用。
    pub async fn open(
        history: &BridgeAiHistory,
        scope: &BridgeSharedAccount,
        account_key: Vec<u8>,
    ) -> Result<Self, BridgeAiError> {
        let key = Zeroizing::new(account_key);
        let db = history.inner.clone();
        let guard = scope.guard.clone();
        task(move || {
            let inner = guard
                .with_current(|| {
                    PersonalMemories::open(
                        &db,
                        key.as_slice().try_into().map_err(|_| AiError::History)?,
                    )
                })
                .map_err(|_| AiError::Cancelled)??;
            Ok(Self { inner, guard })
        })
        .await
    }

    // 只在短本机操作期间持有共享账号许可，不跨网络请求。
    pub(super) async fn access<T: Send + 'static>(
        &self,
        action: impl FnOnce(&PersonalMemories) -> Result<T, AiError> + Send + 'static,
    ) -> Result<T, BridgeAiError> {
        let guard = self.guard.clone();
        let store = self.inner.clone();
        task(move || {
            guard
                .with_current(|| action(&store))
                .map_err(|_| AiError::Cancelled)?
        })
        .await
    }

    /// 仅供已授权普通对话的本机选座使用。关闭记忆时返回空。
    /// # Errors
    /// 账号已失效或读取加密标签失败。
    pub async fn seat_preference(&self) -> Result<Option<BridgeAiSeatPreference>, BridgeAiError> {
        self.access(|store| Ok(store.seat_preference()?.map(Into::into)))
            .await
    }

    /// 管理页可查看全部记录，与对话检索分开。
    /// # Errors
    /// 账号失效、读取或解密失败。
    pub async fn snapshot(&self) -> Result<BridgeAiMemorySnapshot, BridgeAiError> {
        self.access(|store| {
            Ok(BridgeAiMemorySnapshot {
                enabled: store.memory_enabled()?,
                items: store.list_memories()?.into_iter().map(Into::into).collect(),
            })
        })
        .await
    }

    /// # Errors
    /// 账号失效或无法保存开关。
    pub async fn set_enabled(&self, enabled: bool) -> Result<(), BridgeAiError> {
        self.access(move |store| store.set_memory_enabled(enabled))
            .await
    }

    /// 仅供用户在管理页主动保存，未指定 ID 时新增。
    /// # Errors
    /// 账号失效、功能关闭、输入为空、记录已删除或写入失败。
    pub async fn save(
        &self,
        id: Option<String>,
        kind: BridgeAiMemoryKind,
        topic: String,
        text: String,
        study: Option<BridgeAiMemoryStudy>,
    ) -> Result<(), BridgeAiError> {
        self.access(move |store| {
            store
                .save_memory(
                    id.as_deref(),
                    kind.into(),
                    &topic,
                    &text,
                    MemorySource::ExplicitRequest,
                    study.map(Into::into),
                )
                .map(drop)
        })
        .await
    }

    /// # Errors
    /// 账号失效或删除失败。
    pub async fn delete(&self, id: String) -> Result<(), BridgeAiError> {
        self.access(move |store| store.delete_memory(&id)).await
    }

    /// # Errors
    /// 账号失效或清空失败。保留记忆开关和对话历史。
    pub async fn clear(&self) -> Result<(), BridgeAiError> {
        self.access(PersonalMemories::clear_memories).await
    }

    /// 退出本机同步并清空本账号的对话和记忆。保留密钥，不传播删除。
    /// # Errors
    /// 已换号、权限撤销或本地清理失败。
    pub async fn clear_local_data(&self) -> Result<(), BridgeAiError> {
        self.access(PersonalMemories::clear_local_data).await
    }
}

impl From<MemoryKind> for BridgeAiMemoryKind {
    fn from(value: MemoryKind) -> Self {
        match value {
            MemoryKind::Preference => BridgeAiMemoryKind::Preference,
            MemoryKind::Goal => BridgeAiMemoryKind::Goal,
            MemoryKind::LearningExperience => BridgeAiMemoryKind::LearningExperience,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[tokio::test]
    async fn 停用记忆时不提供座位偏好() {
        let root = ubaa_test_support::test_temp_dir("bridge_memory_off").unwrap();
        for (name, value) in [
            ("materials.lock", ""),
            ("transaction.v1", "UBAA1:C"),
            ("account-generation.v1", "UBAA1:1"),
        ] {
            fs::write(root.join(name), value).unwrap();
        }
        let dir = root.to_string_lossy().into_owned();
        let scope = BridgeSharedAccount::capture(dir.clone(), 1, false).unwrap();
        let history = BridgeAiHistory::open(dir, "b".repeat(32)).await.unwrap();
        let db = BridgeAiMemories::open(&history, &scope, vec![7; 32])
            .await
            .unwrap();
        assert!(db.seat_preference().await.unwrap().is_none());
        assert!(!db.snapshot().await.unwrap().enabled);
    }

    #[test]
    fn 管理快照还原每种偏好时不丢失本机排序和排期信息() {
        for study in [
            MemoryStudy {
                study_window: Some((540, 960)),
                ..MemoryStudy::default()
            },
            MemoryStudy {
                seating: Some(Box::new(SeatPreference {
                    name: Some("靠窗".into()),
                    ..SeatPreference::default()
                })),
                ..MemoryStudy::default()
            },
            MemoryStudy {
                course: Some("离散数学".into()),
                difficulty: true,
                ..MemoryStudy::default()
            },
        ] {
            let original = PersonalMemory {
                id: "1".into(),
                kind: if study.difficulty {
                    MemoryKind::LearningExperience
                } else {
                    MemoryKind::Preference
                },
                topic: "课程".into(),
                text: "偏好".into(),
                source: MemorySource::ExplicitRequest,
                study: Some(study.clone()),
                updated_at_ms: 1,
            };
            let snapshot = BridgeAiMemory::from(original);
            assert!(
                snapshot
                    .study
                    .is_some_and(|item| MemoryStudy::from(item) == study)
            );
        }
    }

    #[tokio::test]
    async fn edit_and_restore_study_through_account_bound_handle() {
        let root = ubaa_test_support::test_temp_dir("bridge_ai_study").unwrap();
        for (name, value) in [
            ("materials.lock", ""),
            ("transaction.v1", "UBAA1:C"),
            ("account-generation.v1", "UBAA1:1"),
        ] {
            fs::write(root.join(name), value).unwrap();
        }
        let dir = root.to_string_lossy().into_owned();
        let scope = BridgeSharedAccount::capture(dir.clone(), 1, false).unwrap();
        let history = BridgeAiHistory::open(dir, "a".repeat(32)).await.unwrap();
        let memories = BridgeAiMemories::open(&history, &scope, vec![7; 32])
            .await
            .unwrap();
        memories.set_enabled(true).await.unwrap();
        memories
            .save(
                None,
                BridgeAiMemoryKind::LearningExperience,
                "极限".into(),
                "复习笔记".into(),
                Some(BridgeAiMemoryStudy {
                    study_window: None,
                    seating: None,
                    difficulty: false,
                    due_date: None,
                    progress: None,
                    status: None,
                    follow_up: false,
                    course: Some("微积分".into()),
                    term: Some("春季".into()),
                    favorite: true,
                }),
            )
            .await
            .unwrap();
        let old = memories.snapshot().await.unwrap().items.pop().unwrap();
        memories
            .save(
                Some(old.id.clone()),
                BridgeAiMemoryKind::Goal,
                "练习".into(),
                "练习题".into(),
                None,
            )
            .await
            .unwrap();
        assert!(memories.snapshot().await.unwrap().items[0].study.is_none());
        memories
            .save(
                Some(old.id.clone()),
                old.kind,
                old.topic,
                old.text,
                old.study,
            )
            .await
            .unwrap();
        let reopened = BridgeAiMemories::open(&history, &scope, vec![7; 32])
            .await
            .unwrap();
        let mut snapshot = reopened.snapshot().await.unwrap();
        assert_eq!(snapshot.items.len(), 1);
        let item = snapshot.items.pop().unwrap();
        assert_eq!(item.id, old.id);
        let study = item.study.unwrap();
        assert!(study.favorite);
        assert_eq!(study.course.as_deref(), Some("微积分"));
        assert_eq!(study.term.as_deref(), Some("春季"));
        assert_eq!(
            history.search_messages("复习笔记".into()).await.unwrap(),
            Vec::<String>::new()
        );
        fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
        assert!(reopened.snapshot().await.is_err());
        assert!(reopened.seat_preference().await.is_err());
        assert!(
            memories
                .save(Some(item.id), item.kind, item.topic, item.text, Some(study))
                .await
                .is_err()
        );
    }
}
