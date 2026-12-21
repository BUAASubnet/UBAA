//! 研讨室预约 handler。

use crate::command::io::schema::CliFeature;
use ubaa_core::facade::{
    CgyyCancelOrderRequest, CgyyCancelOrderResult, ErrorCode, ErrorKind, Result, Routed,
    RoutedError, RoutedResult, UbaaError,
};

use crate::command::args::{CgyyArgs, CgyyCommand};
use crate::command::backend::RoutedCliBackend;
use crate::command::execute::routed_readonly;
use crate::command::io::human::safe_lock_code_value;
use crate::command::io::input::{invalid_input, read_cgyy_request_stdin};
use crate::command::io::schema::CommandOutput;

pub(in crate::command::execute) async fn run_routed_cgyy<B: RoutedCliBackend + Send>(
    arguments: CgyyArgs,
    backend: &mut B,
    input: &mut impl std::io::BufRead,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        CgyyCommand::Sites => routed_readonly(backend.cgyy_sites().await, CliFeature::Cgyy),
        CgyyCommand::Purposes => routed_readonly(backend.cgyy_purposes().await, CliFeature::Cgyy),
        CgyyCommand::Day { site_id, date } => {
            routed_readonly(backend.cgyy_day(site_id, &date).await, CliFeature::Cgyy)
        }
        CgyyCommand::Orders { page, size } => {
            routed_readonly(backend.cgyy_orders(page, size).await, CliFeature::Cgyy)
        }
        CgyyCommand::Detail { id } => {
            routed_readonly(backend.cgyy_order_detail(id).await, CliFeature::Cgyy)
        }
        CgyyCommand::LockCode => {
            backend
                .cgyy_lock_code()
                .await
                .map(|Routed { data, resolution }| Routed {
                    data: CommandOutput::Readonly {
                        data: safe_lock_code_value(&data),
                        route: resolution.mode,
                        feature: CliFeature::Cgyy,
                        incomplete: None,
                    },
                    resolution,
                })
        }
        CgyyCommand::Cancel { id, confirm_write } => {
            if !confirm_write {
                return Err(RoutedError {
                    error: invalid_input("取消预约是写操作，必须显式指定 --confirm-write"),
                    resolution: None,
                });
            }
            let request = normalize_cancel_request(id).map_err(|error| RoutedError {
                error,
                resolution: None,
            })?;
            let result = backend
                .cgyy_cancel_order(request)
                .await
                .and_then(|mut routed| {
                    routed.data =
                        safe_cancel_result(&routed.data).map_err(|error| RoutedError {
                            error,
                            resolution: Some(routed.resolution),
                        })?;
                    Ok(routed)
                })
                .map_err(sanitize_routed_cancel_error);
            routed_readonly(result, CliFeature::Cgyy)
        }
        CgyyCommand::Submit {
            request_stdin,
            confirm_write,
        } => {
            if !confirm_write {
                return Err(RoutedError {
                    error: invalid_input("预约是写操作，必须显式指定 --confirm-write"),
                    resolution: None,
                });
            }
            if !request_stdin {
                return Err(RoutedError {
                    error: invalid_input("预约请求含敏感字段，必须显式指定 --request-stdin"),
                    resolution: None,
                });
            }
            let request = read_cgyy_request_stdin(input).map_err(|error| RoutedError {
                error,
                resolution: None,
            })?;
            let result = backend.cgyy_submit_reservation(request).await;
            routed_readonly(result, CliFeature::Cgyy)
        }
    }
}

fn normalize_cancel_request(order_id: i32) -> Result<CgyyCancelOrderRequest> {
    if order_id <= 0 {
        return Err(invalid_input("研讨室订单编号必须为正整数"));
    }
    Ok(CgyyCancelOrderRequest { order_id })
}

fn safe_cancel_result(result: &CgyyCancelOrderResult) -> Result<CgyyCancelOrderResult> {
    if !result.success {
        return Err(UbaaError::new(
            ErrorCode::UpstreamChanged,
            ErrorKind::Upstream,
            false,
            "研讨室订单取消资格核对响应无效",
        ));
    }
    Ok(CgyyCancelOrderResult {
        success: true,
        message: "研讨室订单已取消".to_owned(),
    })
}

fn sanitize_cancel_error(error: UbaaError) -> UbaaError {
    match error.code {
        ErrorCode::UpstreamChanged => UbaaError::new(
            ErrorCode::UpstreamChanged,
            ErrorKind::Upstream,
            false,
            "研讨室订单取消资格核对响应无效",
        ),
        _ => error,
    }
}

fn sanitize_routed_cancel_error(mut error: RoutedError) -> RoutedError {
    error.error = sanitize_cancel_error(error.error);
    error
}

#[cfg(test)]
mod tests {
    use serde_json::Value;

    use super::sanitize_cancel_error;
    use crate::command::io::render::render_routed_result;
    use crate::command::io::schema::CliFeature;
    use ubaa_core::facade::{ConnectionMode, ErrorCode, ErrorKind, RoutedError, UbaaError};

    fn render_error(error: UbaaError) -> Value {
        let mut stdout = Vec::new();
        let mut stderr = Vec::new();
        let exit = render_routed_result(
            true,
            CliFeature::Cgyy,
            Err(RoutedError {
                error,
                resolution: Some(ubaa_core::facade::RouteResolution {
                    mode: ConnectionMode::Direct,
                    policy: ubaa_core::facade::RoutePolicy::Direct,
                    diagnostic: ubaa_core::facade::RouteDiagnostic {
                        network: ubaa_core::facade::NetworkState::Unknown,
                        initial_route: ConnectionMode::Direct,
                        mode: ConnectionMode::Direct,
                        used_fallback: false,
                    },
                }),
            }),
            &mut stdout,
            &mut stderr,
        );

        assert_eq!(exit, 6);
        assert_eq!(stderr.len(), 0);
        serde_json::from_slice(&stdout).expect("解析场馆写入错误 JSON")
    }

    #[test]
    fn 场馆取消资格变更错误脱敏且不包含原始异常正文() {
        let cancel = render_error(sanitize_cancel_error(UbaaError::new(
            ErrorCode::UpstreamChanged,
            ErrorKind::Upstream,
            false,
            "RAW-CANCEL token=PRIVATE",
        )));

        assert_eq!(cancel["error"]["message"], "研讨室订单取消资格核对响应无效");
        assert!(!cancel.to_string().contains("RAW-CANCEL"));
        assert!(!cancel.to_string().contains("PRIVATE"));
    }
}
