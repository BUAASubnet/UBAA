use super::{
    CampusClient, ReadError, ReadResult,
    info_types::{
        AppStatus, CampusInfoPage, CampusInfoRequest, CampusInfoScope, Department, DormitoryFact,
        ElectricityFact, ElectricityMeterFact, ExerciseProgress, FitnessFact, FitnessMetrics,
        MetricAmount, NetworkFact,
    },
    route,
};
use ubaa_core::facade::{
    CachePayload, CacheQuery, CampusAmount, CampusMetric, ConnectionMode, NetworkState,
    ReadonlyFeature, RouteResolution,
};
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
            if matches!(request.scope, CampusInfoScope::CampusCard) {
                page.campus_card = Some(amount(
                    metrics.card_balance.ok_or(ReadError::Unavailable)?.value,
                ));
            } else {
                page.unread_count = Some(
                    metrics
                        .unread_mail
                        .ok_or(ReadError::Unavailable)?
                        .value
                        .try_into()
                        .map_err(|_| ReadError::Unavailable)?,
                );
            }
            return Ok(page);
        }
        match request.scope {
            CampusInfoScope::CampusGuide => {
                page.campus_guide = Some(super::guide::search(request.query.as_deref()));
            }
            CampusInfoScope::AppStatus => page.app_status = Some(self.app_status().await),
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
            CampusInfoScope::ExerciseRecords => {
                let (number, size) = request.pagination.unwrap_or((1, 20));
                let mut records = self.client.ygdk_records(number, size, None).await?.data;
                for row in &mut records.content {
                    row.images.clear();
                }
                page.exercise_records = Some(records);
            }

            CampusInfoScope::Finance => self.finance(&mut page).await?,
            CampusInfoScope::Reimbursements => self.reimbursements(&mut page).await?,

            CampusInfoScope::Fitness => self.fitness(&mut page, request.term).await?,
            CampusInfoScope::Dormitory => self.dormitory(&mut page).await?,
            CampusInfoScope::Electricity => self.electricity(&mut page).await?,
        }
        if matches!(
            request.scope,
            CampusInfoScope::Finance | CampusInfoScope::Reimbursements
        ) {
            page.stale |= !self.online;
            page.select_finance(request.query.as_deref());
        }
        Ok(page)
    }

    async fn dormitory(&self, page: &mut CampusInfoPage) -> ReadResult<()> {
        let dorm = self.client.dormitory_info().await?.data;
        page.dormitory = Some(DormitoryFact {
            campus: dorm.campus,
            area: dorm.area,
            building: dorm.building,
            floor: dorm.floor,
            room: dorm.room,
            bed: dorm.bed,
        });
        Ok(())
    }

    async fn electricity(&self, page: &mut CampusInfoPage) -> ReadResult<()> {
        let snapshot = self.client.dormitory_meters().await?.data;
        page.partial = snapshot.meter_notice.is_some();
        page.electricity = Some(ElectricityFact {
            meters: snapshot
                .meters
                .into_iter()
                .map(|meter| ElectricityMeterFact {
                    kind: meter.kind,
                    remaining_kwh: meter.remaining_kwh,
                    unit_price_yuan: fixed_u32(u64::from(meter.unit_price_ten_thousandths), 4),
                    estimated_fee_yuan: fixed_i64(meter.reference_amount_cents, 2),
                    reading_time: meter.reading_time,
                })
                .collect(),
            meter_notice: snapshot.meter_notice,
        });
        Ok(())
    }

    async fn app_status(&self) -> AppStatus {
        let (mode, network) = status_route(
            self.online,
            self.route,
            self.client
                .resolve_route_for_feature(ReadonlyFeature::Schedule),
        )
        .await;
        AppStatus {
            route: route(mode),
            campus_network: Some(
                match network {
                    NetworkState::Campus => "campus",
                    NetworkState::OffCampus => "off_campus",
                    NetworkState::Unknown => "unknown",
                }
                .into(),
            ),
            local_sessions: Some(self.client.active_routes().into_iter().map(route).collect()),
            online: self.online,
            campus: self.campus.clone(),
        }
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
        let items: Vec<String> = data
            .items
            .into_iter()
            .filter(|item| {
                item.submit_eligibility == ubaa_core::facade::ActionEligibility::Allowed
                    && item.submit_target.is_some()
                    && !item.name.trim().is_empty()
            })
            .map(|item| item.name)
            .collect();
        page.exercise_items = (!items.is_empty()).then_some(items);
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
        page.finance = Some(data.entries.into_iter().map(Into::into).collect());
        Ok(())
    }

    async fn reimbursements(&self, page: &mut CampusInfoPage) -> ReadResult<()> {
        let (CachePayload::FinancePrivateReimbursements(data), stale) = self
            .cached(CacheQuery::FinancePrivateReimbursements, 1800, async {
                Ok(CachePayload::FinancePrivateReimbursements(
                    self.client.finance_private_reimbursements().await?.data,
                ))
            })
            .await?
        else {
            return Err(ReadError::Unavailable);
        };
        page.stale = stale;
        page.partial = data.entries.len() < data.total as usize;
        page.reimbursements = Some(data.entries.into_iter().map(Into::into).collect());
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
        project_fitness(page, result.data)
    }
}

fn fixed_u32(value: u64, scale: usize) -> String {
    let base = 10_u64.pow(u32::try_from(scale).expect("decimal scale fits u32"));
    let whole = value / base;
    let fraction = format!("{:0width$}", value % base, width = scale)
        .trim_end_matches('0')
        .to_owned();
    if fraction.len() < 2 {
        format!("{whole}.{fraction:0<2}")
    } else {
        format!("{whole}.{fraction}")
    }
}
fn fixed_i64(value: i64, scale: usize) -> String {
    let sign = if value < 0 { "-" } else { "" };
    format!("{sign}{}", fixed_u32(value.unsigned_abs(), scale))
}
fn project_fitness(
    page: &mut CampusInfoPage,
    data: ubaa_core::facade::HealthCloudPage,
) -> ReadResult<()> {
    let year = data
        .years
        .iter()
        .find(|row| Some(&row.key) == data.selected_year.as_ref())
        .ok_or(ReadError::Unavailable)?
        .year;
    let report = data.report.ok_or(ReadError::Unavailable)?;
    page.fitness_metrics = Some(FitnessMetrics {
        year,
        available_years: data.years.iter().map(|row| row.year).collect(),
        height_cm: report.height_cm,
        weight_kg: report.weight_kg,
        lung_ml: report.lung_ml,
        reach_cm: report.reach_cm,
    });
    page.fitness = Some(
        report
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
#[test]
fn fitness_preserves_zero_and_hides_year_keys() {
    use ubaa_core::facade::{HealthCloudPage, HealthCloudReport, HealthCloudYear};
    let mut page = CampusInfoPage::default();
    let data = HealthCloudPage {
        years: vec![HealthCloudYear {
            year: 2026,
            key: "private".into(),
        }],
        selected_year: Some("private".into()),
        report: Some(HealthCloudReport {
            height_cm: Some(170.0),
            weight_kg: Some(60.0),
            lung_ml: Some(4100.0),
            reach_cm: Some(0.0),
            events: vec![],
        }),
    };
    project_fitness(&mut page, data).unwrap();
    assert_eq!(
        serde_json::json!(page.fitness_metrics),
        serde_json::json!({"year":2026,"available_years":[2026],"height_cm":170.0,"weight_kg":60.0,"lung_ml":4100.0,"reach_cm":0.0})
    );
}
async fn status_route(
    online: bool,
    saved: ConnectionMode,
    resolve: impl Future<Output = RouteResolution>,
) -> (ConnectionMode, NetworkState) {
    if !online {
        return (saved, NetworkState::Unknown);
    }
    let resolution = resolve.await;
    (resolution.mode, resolution.diagnostic.network)
}
#[test]
fn offline_status_never_polls_gateway() {
    use futures_util::FutureExt;
    let result = status_route(false, ConnectionMode::WebVpn, async {
        panic!("离线禁止探测")
    })
    .now_or_never();
    assert_eq!(
        result,
        Some((ConnectionMode::WebVpn, NetworkState::Unknown))
    );
}

#[test]
fn dormitory_amounts_use_fixed_decimal_without_float_rounding() {
    assert_eq!(fixed_u32(4883, 4), "0.4883");
    assert_eq!(fixed_u32(4800, 4), "0.48");
    assert_eq!(fixed_i64(4224, 2), "42.24");
    assert_eq!(fixed_i64(-5, 2), "-0.05");
}
