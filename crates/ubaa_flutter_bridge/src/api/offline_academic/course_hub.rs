use super::{
    BridgeConnectionMode, BridgeError, BridgeOfflineCache, BridgeWeek, BridgeWeeklySchedule,
    cache_error, local_task, map_weekly_schedule, map_weeks,
};

#[derive(Clone, Debug)]
pub struct BridgeCourseHubWeek {
    pub week: BridgeWeek,
    pub schedule: BridgeWeeklySchedule,
}

#[cfg(test)]
fn complete_weeks(
    weeks: Vec<BridgeWeek>,
    mut read: impl FnMut(i32) -> Result<Option<BridgeWeeklySchedule>, BridgeError>,
) -> Result<Vec<BridgeCourseHubWeek>, BridgeError> {
    let mut result = Vec::with_capacity(weeks.len());
    for week in weeks {
        let Some(schedule) = read(week.serial_number)? else {
            return Ok(vec![]);
        };
        result.push(BridgeCourseHubWeek { week, schedule });
    }
    Ok(result)
}

impl BridgeOfflineCache {
    /// 只投影完整导入的各周，未导入返回空集合。
    ///
    /// # Errors
    /// 账号不可用、范围无效或导入记录损坏时返回本地错误。
    pub async fn course_hub_schedule(
        &self,
        route: BridgeConnectionMode,
        term: String,
    ) -> Result<Vec<BridgeCourseHubWeek>, BridgeError> {
        let cache = self.cache.clone();
        local_task(move || {
            let pairs = cache
                .read_imported_course_hub_schedule(
                    route.into(),
                    &term,
                    chrono::Utc::now().timestamp(),
                )
                .map_err(cache_error)?;
            let (weeks, schedules): (Vec<_>, Vec<_>) = pairs.into_iter().unzip();
            Ok(map_weeks(weeks)
                .into_iter()
                .zip(schedules.into_iter().map(map_weekly_schedule))
                .map(|(week, schedule)| BridgeCourseHubWeek { week, schedule })
                .collect())
        })
        .await
    }

    /// # Errors
    /// 账号或本地仓库不可用时返回缓存错误。
    pub async fn read_judge_overrides(&self, term: String) -> Result<Vec<String>, BridgeError> {
        let cache = self.cache.clone();
        local_task(move || cache.read_judge_overrides(&term).map_err(cache_error)).await
    }

    /// # Errors
    /// 账号或范围无效、保存失败时返回缓存错误。
    pub async fn set_judge_link(
        &self,
        term: String,
        course_id: String,
        linked: bool,
    ) -> Result<(), BridgeError> {
        let cache = self.cache.clone();
        local_task(move || {
            cache
                .set_judge_link(&term, &course_id, linked)
                .map_err(cache_error)
        })
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::super::core;
    use super::*;

    #[test]
    fn 缺少后续周时不返回不完整的学期课表() {
        let weeks = map_weeks(
            (1..=2)
                .map(|serial_number| core::Week {
                    serial_number,
                    ..Default::default()
                })
                .collect(),
        );
        let mut reads = Vec::new();
        let result = complete_weeks(weeks, |number| {
            reads.push(number);
            Ok((number == 1).then(|| map_weekly_schedule(core::WeeklySchedule::default())))
        })
        .unwrap();
        assert_eq!(reads, [1, 2]);
        assert!(result.is_empty());
    }
}
