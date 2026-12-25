use super::{
    CampusOutcome, CampusWrite, PreparedWrite, ReadError, ReadResult, write_error_outcome,
};
use crate::backend::CampusClient;
use ubaa_core::facade::{ConnectionMode, IhomeReaction};

#[derive(Clone)]
pub struct AppealChange {
    pub id: i64,
    pub mine: bool,
    pub reaction: IhomeReaction,
    pub enabled: bool,
    pub route: Option<ConnectionMode>,
}
impl AppealChange {
    fn operation(&self, current: Option<bool>) -> ReadResult<&'static str> {
        let action = match (self.reaction, self.enabled) {
            (IhomeReaction::Follow, true) => "关注该诉求",
            (IhomeReaction::Follow, false) => "取消关注该诉求",
            (IhomeReaction::Support, true) => "附议该诉求",
            (IhomeReaction::Support, false) => "取消附议该诉求",
        };
        if current.ok_or_else(|| ReadError::Business("无法确认当前表态，请刷新诉求详情".into()))?
            == self.enabled
        {
            return Err(ReadError::Business(format!("已{action}，无需重复提交")));
        }
        Ok(action)
    }
}
impl CampusClient {
    pub(super) async fn prepare_appeal(
        &self,
        mut change: AppealChange,
    ) -> ReadResult<PreparedWrite> {
        if !self.online {
            return Err(ReadError::Unavailable);
        }
        let detail = self.client.ihome_detail(change.id, change.mine).await?;
        if detail.data.id != change.id
            || change
                .route
                .is_some_and(|route| route != detail.resolution.mode)
        {
            return Err(ReadError::Stale);
        }
        change.route = Some(detail.resolution.mode);
        let current = match change.reaction {
            IhomeReaction::Follow => detail.data.is_followed,
            IhomeReaction::Support => detail.data.is_supported,
        };
        let action = change.operation(current)?;
        Ok(PreparedWrite {
            action_label: action.into(),
            target: detail.data.content,
            consequence: action.into(),
            command: CampusWrite::Appeal(change),
            conflicts: vec![],
            baseline: None,
        })
    }
    pub(super) async fn commit_appeal(&self, change: AppealChange) -> CampusOutcome {
        let Some(route) = change.route else {
            return CampusOutcome::Rejected(None);
        };
        match self
            .client
            .ihome_set_reaction(change.id, change.reaction, change.enabled, route)
            .await
        {
            Ok(_) => CampusOutcome::applied(change.id.to_string(), None),
            Err(error) => write_error_outcome(&error.error),
        }
    }
}
#[test]
fn 已达目标或状态未知时不能提交() {
    let change = AppealChange {
        id: 1,
        mine: false,
        reaction: IhomeReaction::Support,
        enabled: true,
        route: None,
    };
    assert!(change.operation(Some(true)).is_err());
    assert!(change.operation(None).is_err());
    assert_eq!(change.operation(Some(false)).unwrap(), "附议该诉求");
    for code in [
        ubaa_core::facade::ErrorCode::Timeout,
        ubaa_core::facade::ErrorCode::OutcomeUnknown,
    ] {
        assert!(matches!(
            write_error_outcome(&ubaa_core::facade::UbaaError::new(
                code,
                ubaa_core::facade::ErrorKind::Network,
                true,
                "请求超时"
            )),
            CampusOutcome::Uncertain
        ));
    }
}
