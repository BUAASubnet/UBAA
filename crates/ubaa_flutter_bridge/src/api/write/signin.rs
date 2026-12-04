//! 扫码签到的本地解析与单次写入。

use std::{
    panic::AssertUnwindSafe,
    sync::{Mutex, atomic::Ordering},
};

use futures_util::FutureExt;
use ubaa_core::facade::{PreparedSigninScan, UbaaClient, UbaaError};

use crate::api::client::{BridgeClient, BridgeError, catch_panic, disposed_error, panic_error};

/// 已解析的二维码课程安排与毫秒时间戳。
#[derive(Clone, Debug)]
pub struct BridgeScannedSigninQr {
    pub course_id: String,
    pub timestamp: String,
}

/// 扫码签到的确定业务结果。
#[derive(Clone, Debug)]
pub struct BridgeSigninActionResult {
    pub code: i32,
    pub success: bool,
    pub message: String,
}

/// 本次扫码的单次准备句柄，签名材料不跨越 FFI。
#[flutter_rust_bridge::frb(opaque)]
#[derive(Debug)]
pub struct BridgeSigninScanPreparation {
    inner: Mutex<Option<PreparedSigninScan>>,
}

#[cfg(test)]
impl BridgeSigninScanPreparation {
    pub(super) fn cancelled_for_test() -> Self {
        Self {
            inner: Mutex::new(None),
        }
    }
}

impl BridgeSigninScanPreparation {
    /// 取消或关闭扫码时立即释放材料。
    #[flutter_rust_bridge::frb(sync)]
    pub fn cancel(&self) {
        self.inner
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take();
    }
}

impl BridgeClient {
    /// 在本地从图片解码二维码文本。
    ///
    /// # Errors
    /// 图片无效、超出大小限制或无法识别二维码时返回输入错误。
    pub async fn decode_qr_image(bytes: Vec<u8>) -> Result<String, BridgeError> {
        tokio::task::spawn_blocking(move || UbaaClient::decode_qr_image(&bytes))
            .await
            .map_err(|_| panic_error())?
            .map_err(|error| BridgeError::from_core(error, None))
    }

    /// 解析签到二维码供宿主对照当前课程。
    ///
    /// # Errors
    /// 二维码地址或签到参数不合法时返回输入错误。
    #[flutter_rust_bridge::frb(sync)]
    pub fn parse_signin_scan_qr(raw: String) -> Result<BridgeScannedSigninQr, BridgeError> {
        let qr = UbaaClient::parse_signin_scan_qr(&raw)
            .map_err(|error| BridgeError::from_core(error, None))?;
        Ok(BridgeScannedSigninQr {
            course_id: qr.course_id,
            timestamp: qr.timestamp,
        })
    }

    /// 打开扫码界面前完成授权并准备本次签名材料。
    /// # Errors
    /// 客户端、路线、会话或签名材料不可用时不返回句柄。
    pub async fn prepare_signin_scan(&self) -> Result<BridgeSigninScanPreparation, BridgeError> {
        catch_panic(async {
            let mut guard = self.inner.lock_primary_shared().await;
            if self.is_disposed.load(Ordering::SeqCst) {
                return Err(disposed_error());
            }
            let client = guard.as_mut().ok_or_else(disposed_error)?;
            let prepared = client
                .prepare_signin_scan()
                .await
                .map_err(BridgeError::from_routed)?;
            if self.is_disposed.load(Ordering::SeqCst) {
                return Err(disposed_error());
            }
            Ok(BridgeSigninScanPreparation {
                inner: Mutex::new(Some(prepared.data)),
            })
        })
        .await
    }

    /// 提交宿主已确认的签到二维码，消费准备时固定账号与路线的材料。
    ///
    /// # Errors
    /// 输入、客户端、会话或路线异常时返回稳定错误，发送后无法确认结果时返回结果未知。
    pub async fn commit_signin_scan(
        &self,
        preparation: &BridgeSigninScanPreparation,
        qr_content: String,
    ) -> Result<BridgeSigninActionResult, BridgeError> {
        let mut observation = None;
        let result = AssertUnwindSafe(async {
            let mut guard = self.inner.lock_primary_shared().await;
            if self.is_disposed.load(Ordering::SeqCst) {
                return Err(disposed_error());
            }
            let client = guard.as_mut().ok_or_else(disposed_error)?;
            let prepared = preparation
                .inner
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .take()
                .ok_or_else(|| {
                    BridgeError::from_core(
                        UbaaError::invalid_input("扫码准备已取消或已经使用"),
                        None,
                    )
                })?;
            observation = Some(client.observe_write_boundary());
            let result = client
                .commit_signin_scan(prepared, &qr_content)
                .await
                .map_err(BridgeError::from_routed)?;
            Ok(BridgeSigninActionResult {
                code: result.data.code,
                success: result.data.success,
                message: result.data.message,
            })
        })
        .catch_unwind()
        .await;
        match result {
            Ok(result) => result,
            Err(_) if observation.is_some_and(|value| value.may_have_been_sent()) => {
                Err(BridgeError::from_core(
                    UbaaError::outcome_unknown("签到结果待核对，请在原路线核对后再操作"),
                    None,
                ))
            }
            Err(_) => Err(panic_error()),
        }
    }
}
