use super::{
    CampusClient, ReadError, ReadResult,
    info_types::{
        AppStatus, CampusInfoPage, CampusInfoRequest, CampusInfoScope, Department,
        ExerciseProgress, FitnessFact, IncomeFact, MetricAmount, NetworkFact,
    },
    route,
};
use ubaa_core::facade::{CachePayload, CacheQuery, CampusAmount, CampusMetric};
fn amount(item: CampusAmount) -> MetricAmount {
    MetricAmount {
        value: item.value,
        unit: item.unit,
    }
}
fn metric<T>(item: CampusMetric<T>) -> ReadResult<T> {
    match item {
        CampusMetric::Success { value, .. } => Ok(value),
        CampusMetric::Failure { error, .. } => Err(error.into()),
    }
}
impl CampusClient {
    pub(super) async fn info(&self, request: CampusInfoRequest) -> ReadResult<CampusInfoPage> {
        let mut page = CampusInfoPage::default();
        if !self.online
            && matches!(
                request.scope,
                CampusInfoScope::CampusCard | CampusInfoScope::UnreadMailCount
            )
        {
            let Some(CachePayload::CampusMetrics(metrics)) = self
                .client
                .read_cached_query(CacheQuery::CampusMetrics)
                .ok()
                .flatten()
                .map(|record| record.payload)
            else {
                return Err(ReadError::Unavailable);
            };
            page.stale = true;
            match request.scope {
                CampusInfoScope::CampusCard => {
                    page.campus_card = Some(amount(
                        metrics.card_balance.ok_or(ReadError::Unavailable)?.value,
                    ));
                }
                CampusInfoScope::UnreadMailCount => {
                    page.unread_count = Some(
                        metrics
                            .unread_mail
                            .ok_or(ReadError::Unavailable)?
                            .value
                            .try_into()
                            .map_err(|_| ReadError::Unavailable)?,
                    );
                }
                CampusInfoScope::Profile
                | CampusInfoScope::Network
                | CampusInfoScope::ExerciseProgress
                | CampusInfoScope::CampusGuide
                | CampusInfoScope::AppStatus
                | CampusInfoScope::Finance
                | CampusInfoScope::Fitness => return Err(ReadError::Unavailable),
            }
            return Ok(page);
        }
        match request.scope {
            CampusInfoScope::CampusGuide => {
                page.campus_guide = Some(super::guide::search(request.query.as_deref()));
            }
            CampusInfoScope::AppStatus => {
                page.app_status = Some(AppStatus {
                    route: route(self.route),
                    online: self.online,
                    campus: self.campus.clone(),
                });
            }
            CampusInfoScope::Profile => {
                let (CachePayload::CampusProfile(data), stale) = self
                    .cached(CacheQuery::CampusProfile, 1800, async {
                        Ok(CachePayload::CampusProfile(
                            self.client.portal_profile().await?.data,
                        ))
                    })
                    .await?
                else {
                    return Err(ReadError::Unavailable);
                };
                page.stale = stale;
                page.partial = data.department.trim().is_empty();
                page.profile = Some(Department {
                    department: data.department,
                    campus: Some(self.campus.clone()),
                });
            }
            CampusInfoScope::CampusCard => {
                page.campus_card = Some(amount(metric(
                    self.client.campus_metrics().await?.data.card_balance,
                )?));
            }
            CampusInfoScope::UnreadMailCount => {
                page.unread_count = Some(
                    metric(self.client.campus_metrics().await?.data.unread_mail)?
                        .try_into()
                        .map_err(|_| ReadError::Unavailable)?,
                );
            }
            CampusInfoScope::Network => self.network(&mut page).await?,

            CampusInfoScope::ExerciseProgress => self.exercise_progress(&mut page).await?,

            CampusInfoScope::Finance => self.finance(&mut page).await?,

            CampusInfoScope::Fitness => self.fitness(&mut page, request.term).await?,
        }
        Ok(page)
    }

    async fn network(&self, page: &mut CampusInfoPage) -> ReadResult<()> {
        let (CachePayload::NetworkUsage(usage), stale) = self
            .cached(CacheQuery::NetworkUsage, 300, async {
                Ok(CachePayload::NetworkUsage(
                    self.client.network_usage().await?.data,
                ))
            })
            .await?
        else {
            return Err(ReadError::Unavailable);
        };
        page.stale |= stale;
        let balance = if self.online {
            match self
                .client
                .campus_metrics()
                .await
                .map_err(ReadError::from)
                .and_then(|result| metric(result.data.network_balance))
            {
                Ok(value) => Some(value),
                Err(error @ (ReadError::AuthRequired | ReadError::Stale)) => {
                    return Err(error);
                }
                Err(_) => {
                    page.partial = true;
                    None
                }
            }
        } else {
            page.partial = true;
            None
        };
        page.network = Some(
            usage
                .products
                .into_iter()
                .map(|item| NetworkFact {
                    product: item.product_name,
                    used: amount(item.used),
                    remaining: item.free_remaining.map(amount),
                    billable_remaining: item.billable_remaining.map(amount),
                    balance: balance.clone().map(amount),
                })
                .collect(),
        );
        Ok(())
    }

    async fn exercise_progress(&self, page: &mut CampusInfoPage) -> ReadResult<()> {
        let data = self.client.ygdk_overview().await?.data;
        page.partial = !data.complete;
        page.stale = data.retained_counts;
        let info = data.summary;
        page.exercise_progress = Some(
            [
                (
                    "term",
                    (!info.term_count_unobserved).then_some(info.term_count),
                    info.term_target,
                ),
                ("month", info.month_count, info.month_target),
                ("week", info.week_count, info.week_target),
                ("day", info.day_count, None),
            ]
            .into_iter()
            .filter_map(|(period, count, target_count)| {
                Some(ExerciseProgress {
                    period: period.into(),
                    completed_count: count?,
                    target_count,
                })
            })
            .collect(),
        );
        Ok(())
    }

    async fn finance(&self, page: &mut CampusInfoPage) -> ReadResult<()> {
        let (CachePayload::FinanceIncomes(data), stale) = self
            .cached(CacheQuery::FinanceIncomes, 1800, async {
                Ok(CachePayload::FinanceIncomes(
                    self.client.finance_incomes().await?.data,
                ))
            })
            .await?
        else {
            return Err(ReadError::Unavailable);
        };
        page.stale = stale;
        page.partial = data.entries.len() < data.total as usize;
        let yuan = |cents: i64| {
            cents
                .to_string()
                .parse::<f64>()
                .ok()
                .map(|value| value / 100.0)
        };
        page.finance = Some(
            data.entries
                .into_iter()
                .map(|row| IncomeFact {
                    date: row.recorded_date,
                    category: row.project_name.or(row.project),
                    amount: row.amount_cents.and_then(yuan),
                    paid: row.paid_cents.and_then(yuan),
                })
                .collect(),
        );
        Ok(())
    }

    async fn fitness(&self, page: &mut CampusInfoPage, term: Option<String>) -> ReadResult<()> {
        let mut result = self.client.health_cloud_page(None).await?;
        if let Some(term) = term {
            let mut matches = result
                .data
                .years
                .iter()
                .filter(|row| row.year.to_string() == term);
            let key = &matches.next().ok_or(ReadError::Stale)?.key;
            if key.is_empty() || matches.next().is_some() {
                return Err(ReadError::Stale);
            }
            if result.data.selected_year.as_ref() != Some(key) {
                let next = self.client.health_cloud_page(Some(key)).await?;
                if next.resolution.mode != result.resolution.mode
                    || next.data.selected_year.as_ref() != Some(key)
                {
                    return Err(ReadError::Stale);
                }
                result = next;
            }
        }
        let data = result.data;
        let year = data
            .years
            .iter()
            .find(|row| Some(&row.key) == data.selected_year.as_ref())
            .ok_or(ReadError::Unavailable)?
            .year;
        page.fitness = Some(
            data.report
                .ok_or(ReadError::Unavailable)?
                .events
                .into_iter()
                .map(|event| FitnessFact {
                    term: year.to_string(),
                    item: event.name,
                    score: event.score,
                    level: event.grade,
                    result: event.result,
                })
                .collect(),
        );
        Ok(())
    }
}
