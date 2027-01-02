use super::{CampusOutcome, CampusWrite, PreparedWrite, ReadError, ReadResult};
use crate::{
    backend::{CampusClient, Space},
    snapshot::{OrderResult, SpaceSlot},
};
use ubaa_core::facade::{
    CgyyCancelOrderRequest, CgyyReservationSelection, CgyyReservationSubmitRequest, ConnectionMode,
    HangzhouCgyyCancelRequest, HangzhouCgyyReservationRequest, LibBookCancelRequest,
    LibBookReserveRequest,
};

#[derive(Clone)]
pub struct BookingChange {
    pub space: Space,
    pub input: BookingInput,
}
#[derive(Clone)]
pub enum BookingInput {
    Seat,
    ResolvedSeat(LibBookReserveRequest),
    Beijing(CgyyReservationSubmitRequest),
    Hangzhou(HangzhouCgyyReservationRequest),
    Cancel(Option<String>),
}

enum Request {
    Seat(LibBookReserveRequest),
    Beijing(CgyyReservationSubmitRequest),
    Hangzhou(HangzhouCgyyReservationRequest),
    CancelSeat(LibBookCancelRequest),
    CancelBeijing(CgyyCancelOrderRequest),
    CancelHangzhou(HangzhouCgyyCancelRequest),
}
fn slot(row: &Space) -> SpaceSlot<'_> {
    SpaceSlot {
        provider: &row.provider,
        route: &row.route,
        title: &row.title,
        building: &row.building,
        start: &row.start,
        end: &row.end,
        site: row.site.as_deref(),
    }
}
impl BookingChange {
    fn request(&self) -> ReadResult<Request> {
        let row = &self.space;
        let day = row.start.get(..10).ok_or(ReadError::Stale)?;
        let order_id = || {
            row.id
                .strip_prefix(&format!("{}:", row.provider))
                .ok_or(ReadError::Stale)?
                .parse()
                .map_err(|_| ReadError::Stale)
        };
        let matches = |site: i32, date: &str, selections: &[CgyyReservationSelection]| {
            let [item] = selections else { return false };
            let group = item
                .venue_space_group_id
                .map_or_else(|| "null".into(), |value| value.to_string());
            date == day
                && row.site.as_ref() == Some(&site.to_string())
                && row.id == item.space_id.to_string()
                && row.segment.as_deref().is_some_and(|segment| {
                    segment.starts_with(&format!("{}:", item.time_id))
                        && segment.ends_with(&format!(":{group}"))
                })
        };
        Ok(match (row.provider.as_str(), &self.input) {
            ("seat", BookingInput::ResolvedSeat(form)) => Request::Seat(form.clone()),
            ("beijing", BookingInput::Beijing(form))
                if matches(form.venue_site_id, &form.reservation_date, &form.selections) =>
            {
                Request::Beijing(form.clone())
            }
            ("hangzhou", BookingInput::Hangzhou(form))
                if matches(form.venue_site_id, &form.reservation_date, &form.selections) =>
            {
                Request::Hangzhou(form.clone())
            }
            ("seat", BookingInput::Cancel(None)) => Request::CancelSeat(LibBookCancelRequest {
                booking_id: row.id.clone(),
                page: row
                    .page
                    .and_then(|value| i32::try_from(value).ok())
                    .ok_or(ReadError::Stale)?,
                limit: 20,
            }),
            ("beijing", BookingInput::Cancel(None)) => {
                Request::CancelBeijing(CgyyCancelOrderRequest {
                    order_id: order_id()?,
                })
            }
            ("hangzhou", BookingInput::Cancel(Some(reason))) => {
                Request::CancelHangzhou(HangzhouCgyyCancelRequest {
                    order_id: order_id()?,
                    reason: reason.clone(),
                })
            }
            _ => return Err(ReadError::Stale),
        })
    }
}
impl CampusClient {
    async fn seat_request(&self, row: &Space) -> ReadResult<LibBookReserveRequest> {
        use crate::backend::spaces::stamp;
        let area_id = row.area.as_ref().ok_or(ReadError::Stale)?;
        let day = row.start.get(..10).ok_or(ReadError::Stale)?;
        let result = self.client.libbook_area_schedule(area_id).await?;
        if crate::backend::route(result.resolution.mode) != row.route {
            return Err(ReadError::Stale);
        }
        let slot = result
            .data
            .days
            .into_iter()
            .find(|entry| entry.day == day)
            .ok_or(ReadError::Stale)?
            .time_slots
            .into_iter()
            .find(|slot| Some(&slot.id) == row.segment.as_ref())
            .ok_or(ReadError::Stale)?;
        let fresh_start = stamp(day, &slot.start).ok_or(ReadError::Stale)?;
        let fresh_end = stamp(day, &slot.end).ok_or(ReadError::Stale)?;
        if fresh_end != row.end || fresh_start < row.start || fresh_start >= fresh_end {
            return Err(ReadError::Stale);
        }
        Ok(LibBookReserveRequest {
            area_id: area_id.clone(),
            seat_id: row.id.clone(),
            day: day.into(),
            segment: slot.id,
            start_time: slot.start,
            end_time: slot.end,
        })
    }
    pub(super) async fn prepare_booking(
        &self,
        mut change: Box<BookingChange>,
    ) -> ReadResult<PreparedWrite> {
        let row = &change.space;
        let cancel = matches!(change.input, BookingInput::Cancel(_));
        if !self.online || !row.eligible {
            return Err(ReadError::Stale);
        }
        if matches!(
            change.input,
            BookingInput::Seat | BookingInput::ResolvedSeat(_)
        ) {
            change.input = BookingInput::ResolvedSeat(self.seat_request(row).await?);
        } else if self.refresh_space(row.clone(), cancel).await?.items.first() != Some(row) {
            return Err(ReadError::Stale);
        }
        let mode = match change.request()? {
            Request::Seat(form) => {
                let result = self.client.preflight_libbook_reserve(&form).await?;
                if result.data.seat_no != row.title {
                    return Err(ReadError::Stale);
                }
                result.resolution.mode
            }
            Request::Beijing(form) => {
                self.client
                    .preflight_cgyy_reservation(&form)
                    .await?
                    .resolution
                    .mode
            }
            Request::Hangzhou(_) => {
                if row.route == "direct" {
                    ConnectionMode::Direct
                } else {
                    ConnectionMode::WebVpn
                }
            }
            Request::CancelSeat(form) => {
                self.client
                    .preflight_libbook_cancel(&form)
                    .await?
                    .resolution
                    .mode
            }
            Request::CancelBeijing(form) => {
                self.client
                    .preflight_cgyy_cancel(&form)
                    .await?
                    .resolution
                    .mode
            }
            Request::CancelHangzhou(form) => {
                self.client
                    .preflight_hangzhou_cgyy_cancel(&form)
                    .await?
                    .resolution
                    .mode
            }
        };
        if crate::backend::route(mode) != row.route {
            return Err(ReadError::Stale);
        }
        let target = format_booking_target(row);
        Ok(PreparedWrite {
            action_label: if cancel {
                "取消预约"
            } else if row.provider == "seat" {
                "预约座位"
            } else {
                "预约场馆"
            }
            .into(),
            target,
            consequence: if cancel {
                "取消后将释放原时段"
            } else {
                "提交该时段的预约申请"
            }
            .into(),
            command: CampusWrite::Booking(change),
            conflicts: vec![],
            baseline: None,
        })
    }
    pub(super) async fn commit_booking(&self, change: BookingChange) -> CampusOutcome {
        let row = &change.space;
        let mode = if row.route == "direct" {
            ConnectionMode::Direct
        } else {
            ConnectionMode::WebVpn
        };
        let cancel = matches!(change.input, BookingInput::Cancel(_));
        let Ok(request) = change.request() else {
            return CampusOutcome::Rejected(None);
        };
        let sent = match request {
            Request::Seat(form) => self
                .client
                .libbook_reserve_if_route_matches(form, mode)
                .await
                .map(|result| (result.data.success, result.data.booking.map(|item| item.id))),
            Request::Beijing(form) => self
                .client
                .cgyy_submit_reservation_if_route_matches(form, mode)
                .await
                .map(|result| {
                    (
                        result.data.success,
                        result
                            .data
                            .receipt
                            .map(|item| format!("beijing:{}", item.order_id)),
                    )
                }),
            Request::Hangzhou(form) => self
                .client
                .hangzhou_cgyy_submit_reservation_if_route_matches(form, mode)
                .await
                .map(|result| (true, Some(format!("hangzhou:{}", result.data.order_id)))),
            Request::CancelSeat(form) => self
                .client
                .libbook_cancel_booking_if_route_matches(form, mode)
                .await
                .map(|result| (result.data.success, Some(row.id.clone()))),
            Request::CancelBeijing(form) => self
                .client
                .cgyy_cancel_order_if_route_matches(form, mode)
                .await
                .map(|result| (result.data.success, Some(row.id.clone()))),
            Request::CancelHangzhou(form) => self
                .client
                .hangzhou_cgyy_cancel_order_if_route_matches(form, mode)
                .await
                .map(|result| (result.data.success, Some(row.id.clone()))),
        };
        let id = match sent {
            Ok((true, id)) => id,
            Err(error) => return super::write_error_outcome(&error.error),
            _ => return CampusOutcome::Rejected(None),
        };
        let Ok(orders) = self.order_evidence(&row.provider).await else {
            return CampusOutcome::Uncertain;
        };
        let mut matches = orders.into_iter().filter(|(actual, _)| {
            slot(row).matches(slot(actual))
                && id.as_ref().map_or(actual.eligible, |id| id == &actual.id)
        });
        let Some((actual, evidence)) = matches.next() else {
            return CampusOutcome::Uncertain;
        };
        if matches.next().is_some() {
            return CampusOutcome::Uncertain;
        }
        match evidence.outcome(cancel, true) {
            OrderResult::Verified => CampusOutcome::applied(actual.id, None),
            OrderResult::Rejected => CampusOutcome::Rejected(None),
            OrderResult::Pending => CampusOutcome::Pending,
            OrderResult::Unknown => CampusOutcome::Uncertain,
        }
    }
}

fn format_booking_target(row: &Space) -> String {
    let place = if row.building.trim().is_empty() || row.title.contains(row.building.trim()) {
        row.title.trim().to_owned()
    } else {
        format!("{} · {}", row.building.trim(), row.title.trim())
    };
    let span = crate::snapshot::display_span(&row.start, Some(&row.end), false);
    format!("{place}（{span}）")
}
