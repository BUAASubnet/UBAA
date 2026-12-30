//! 日程范围快照只读取本机数据，不借用网络客户端。
use super::models::BridgeAgendaError;
use super::school::BridgeAgendaQuery;
use super::{BridgeAgendaStore, date, error, task};
use crate::api::client::BridgeClient;
use ubaa_core::facade as core;

#[derive(Debug)]
pub struct BridgeAgendaExport {
    pub ics: String,
    pub exported_count: u32,
    pub skipped_unknown_time_count: u32,
}

fn result(value: core::AgendaExportResult) -> Result<BridgeAgendaExport, BridgeAgendaError> {
    Ok(BridgeAgendaExport {
        ics: value.ics,
        exported_count: u32::try_from(value.exported_count)
            .map_err(|_| error(core::CacheError::Capacity))?,
        skipped_unknown_time_count: u32::try_from(value.skipped_unknown_time_count)
            .map_err(|_| error(core::CacheError::Capacity))?,
    })
}
use crate::api::mirrors::ConnectionMode;
use crate::frb_generated::RustAutoOpaque;

pub struct BridgeAgendaExportOptions {
    pub query: BridgeAgendaQuery,
    pub include_completed: bool,
    pub deadlines_as_events: bool,
}

impl BridgeAgendaStore {
    /// # Errors
    /// 身份、范围、缓存或日程无效时返回稳定日程错误，不生成残缺成功文件。
    pub async fn export_ics(
        &self,
        options: BridgeAgendaExportOptions,
        client: Option<RustAutoOpaque<BridgeClient>>,
        route: Option<ConnectionMode>,
    ) -> Result<BridgeAgendaExport, BridgeAgendaError> {
        let store = self.store.clone();
        let BridgeAgendaExportOptions {
            query,
            include_completed,
            deadlines_as_events,
        } = options;
        if let Some(client) = client {
            let cache = client
                .read()
                .await
                .local_cache()
                .map_err(|_| error(core::CacheError::Inactive))?
                .ok_or_else(|| error(core::CacheError::Unavailable))?;
            return task(move || {
                result(
                    cache
                        .export_agenda_ics(
                            &store,
                            &query.into_core(route)?,
                            include_completed,
                            deadlines_as_events,
                        )
                        .map_err(error)?
                        .snapshot,
                )
            })
            .await;
        }

        task(move || {
            result(
                store
                    .export_local_ics(&core::AgendaExportOptions {
                        from: date(&query.from)?,
                        to: date(&query.to)?,
                        generated_at: query.now.try_into()?,
                        include_hidden: query.include_hidden,
                        include_completed,
                        deadlines_as_events,
                    })
                    .map_err(error)?,
            )
        })
        .await
    }
}
