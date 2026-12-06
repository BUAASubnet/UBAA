//! 在线扫描的同课程预取，返回前收尾整组请求。
use super::{JudgeOnlineScan, OfflineReadError, RoutedError, UbaaClient};
use crate::features::judge::parallel::PreparedDetail;

impl UbaaClient {
    pub(super) async fn prepare_online_judge_details(
        &self,
        plan: &mut JudgeOnlineScan,
    ) -> Result<Option<PreparedDetail>, OfflineReadError> {
        let mut prepared = plan.cursor.take_prepared();
        if prepared.is_none() {
            let network = self.network_control();
            let mut runtime = self.runtime_for(plan.resolution.mode);
            let state = runtime.feature_state();
            let assignments: Vec<_> = plan
                .cursor
                .pending_assignments()
                .iter()
                .take(4)
                .take_while(|a| !plan.cursor.has_prepared(a) && !plan.reusable_detail(&state, a))
                .cloned()
                .collect();
            drop(state);
            if assignments.len() >= 2 {
                let results = network
                    .run_read(
                        plan.resolution.mode,
                        plan.resolution.mode == crate::domain::ConnectionMode::Direct
                            && plan.resolution.policy == crate::domain::RoutePolicy::Auto
                            && plan.resolution.diagnostic.network
                                == crate::connection::NetworkState::OffCampus,
                        Box::pin(async move {
                            crate::features::judge::parallel::read_same_course_details(
                                &mut runtime,
                                &assignments,
                            )
                            .await
                        }),
                    )
                    .await
                    .map_err(|error| {
                        OfflineReadError::Read(RoutedError {
                            error,
                            resolution: Some(plan.resolution),
                        })
                    })?;
                self.validate_judge_online(plan)?;
                for result in results {
                    plan.cursor.push_prepared(result);
                }
                prepared = plan.cursor.take_prepared();
            }
        }
        Ok(prepared)
    }
}
