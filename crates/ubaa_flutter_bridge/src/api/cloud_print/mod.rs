//! 云打印的 typed 宿主投影。
#![allow(clippy::missing_errors_doc)]

use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::{PrintDocument, PrintRecords, PrintStation};
use ubaa_core::facade::{UbaaError, cloud_print as core};

#[cfg(test)]
mod tests;
pub struct BridgePrintFile {
    pub path: String,
    pub name: String,
}

pub enum BridgePrintPaper {
    Original,
    A4,
    A3,
}

pub enum BridgePrintDuplex {
    Single,
    LongEdge,
    ShortEdge,
}

pub enum BridgePrintRecordKind {
    Print,
    Copy,
    Scan,
}

pub struct BridgePrintOptions {
    pub color: bool,
    pub paper: BridgePrintPaper,
    pub duplex: BridgePrintDuplex,
    pub copies: u32,
    pub from_page: Option<u32>,
    pub to_page: Option<u32>,
}

impl BridgeClient {
    pub async fn cloud_print_documents(
        &self,
        scans: bool,
    ) -> Result<Vec<PrintDocument>, BridgeError> {
        let client = self.current_client()?;
        let rows = client
            .cloud_print_documents(scans)
            .await
            .map_err(BridgeError::from_routed)?;
        Ok(rows.data)
    }

    pub async fn cloud_print_preview(&self, id: String, page: u32) -> Result<Vec<u8>, BridgeError> {
        let client = self.current_client()?;
        client
            .cloud_print_preview(&id, page)
            .await
            .map(|routed| routed.data)
            .map_err(BridgeError::from_routed)
    }
    pub async fn cloud_print_export_scan(
        &self,
        ids: Vec<String>,
        as_pdf: bool,
        output_path: Option<String>,
    ) -> Result<Option<Vec<u8>>, BridgeError> {
        let client = self.current_client()?;
        let path = output_path.as_deref().map(std::path::Path::new);
        match (as_pdf, path) {
            (true, Some(path)) => client
                .cloud_print_scan_pdf_to_file(ids, path)
                .await
                .map(|_| None),
            (true, None) => client
                .cloud_print_scan_pdf(ids)
                .await
                .map(|result| Some(result.data)),
            (false, path) => {
                let [id] = ids.as_slice() else {
                    return Err(BridgeError::from_core(
                        UbaaError::invalid_input("单张扫描导出需要一个文件编号"),
                        None,
                    ));
                };
                match path {
                    Some(path) => client
                        .cloud_print_scan_to_file(id, path)
                        .await
                        .map(|_| None),
                    None => client
                        .cloud_print_scan(id)
                        .await
                        .map(|result| Some(result.data)),
                }
            }
        }
        .map_err(BridgeError::from_routed)
    }
    pub async fn cloud_print_delete(
        &self,
        scans: bool,
        ids: Vec<String>,
    ) -> Result<Vec<Option<BridgeError>>, BridgeError> {
        let client = self.current_client()?;
        let results = client
            .cloud_print_delete(scans, ids)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = results.resolution.mode;
        Ok(results
            .data
            .into_iter()
            .map(|result| {
                result
                    .err()
                    .map(|error| BridgeError::from_core(error, Some(route)))
            })
            .collect())
    }

    pub async fn cloud_print_upload(
        &self,
        files: Vec<BridgePrintFile>,
        options: BridgePrintOptions,
    ) -> Result<Vec<Option<BridgeError>>, BridgeError> {
        let client = self.current_client()?;
        let pages = match (options.from_page, options.to_page) {
            (None, None) => None,
            (Some(from), Some(to)) => Some((from, to)),
            _ => {
                return Err(BridgeError::from_core(
                    UbaaError::invalid_input("请填写完整的打印页码范围"),
                    None,
                ));
            }
        };
        let options = core::PrintOptions {
            color: options.color,
            paper: match options.paper {
                BridgePrintPaper::Original => -1,
                BridgePrintPaper::A4 => 9,
                BridgePrintPaper::A3 => 8,
            },
            duplex: match options.duplex {
                BridgePrintDuplex::Single => 1,
                BridgePrintDuplex::LongEdge => 2,
                BridgePrintDuplex::ShortEdge => 3,
            },
            copies: options.copies,
            pages,
        };
        let files = files
            .into_iter()
            .map(|file| core::PrintFile {
                path: file.path.into(),
                name: file.name,
            })
            .collect();
        let results = client
            .cloud_print_upload(files, options)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = results.resolution.mode;
        Ok(results
            .data
            .into_iter()
            .map(|result| {
                result
                    .err()
                    .map(|error| BridgeError::from_core(error, Some(route)))
            })
            .collect())
    }

    pub async fn cloud_print_stations(&self) -> Result<Vec<PrintStation>, BridgeError> {
        let client = self.current_client()?;
        let rows = client
            .cloud_print_stations()
            .await
            .map_err(BridgeError::from_routed)?;
        Ok(rows.data)
    }

    pub async fn cloud_print_records(
        &self,
        begin: String,
        end: String,
        kind: BridgePrintRecordKind,
        page: u32,
    ) -> Result<PrintRecords, BridgeError> {
        let client = self.current_client()?;
        let kind = match kind {
            BridgePrintRecordKind::Print => 1,
            BridgePrintRecordKind::Copy => 2,
            BridgePrintRecordKind::Scan => 4,
        };
        let result = client
            .cloud_print_records(&begin, &end, kind, page)
            .await
            .map_err(BridgeError::from_routed)?;
        Ok(result.data)
    }
}
