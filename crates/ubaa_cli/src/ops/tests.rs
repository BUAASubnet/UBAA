use super::*;
use crate::{command::CommandControl, session::Session, vault::Vault};
use serde_json::json;
use ubaa_core::facade::{ErrorCode, ErrorKind, UbaaError};
use ubaa_test_support::test_temp_dir;

async fn partial(_: Arc<OperationContext>, _: Empty) -> Result<OpSuccess, OpError> {
    let mut result = OpSuccess::new(json!({"target":{"id":7},"completed":[1,2]}));
    result.partial_error = Some(
        UbaaError::new(
            ErrorCode::NetworkError,
            ErrorKind::Network,
            true,
            "合成写入中断",
        )
        .into(),
    );
    Ok(result)
}

#[tokio::test]
async fn 部分写入保留目标和错误且取消不影响下次调用() {
    let root = test_temp_dir("ops_partial").unwrap();
    let vault = Vault::memory(root.join("vault")).unwrap();
    let session = Session::open(root.to_path_buf(), Arc::new(vault), || true)
        .await
        .unwrap();
    let ctx = OperationContext::with_factory(session, |_| panic!("合成结果不访问网络"));
    let mut registry = OpRegistry::default();
    define_op!(registry;
        fixture.partial, ["fixture","partial"], "合成部分写入", SchoolWrite, true, None, partial;
    );
    let op = &registry[0];
    let result = (op.execute)(Arc::new(ctx.clone()), json!({}))
        .await
        .unwrap();
    let serialized = json!(result);
    assert_eq!(serialized["data"]["target"]["id"], 7);
    assert_eq!(serialized["partialError"]["retryable"], false);
    assert!(
        jsonschema::validator_for(&(op.output_schema)())
            .unwrap()
            .is_valid(&serialized)
    );
    let control = CommandControl::default();
    control.cancel();
    let cancelled = Arc::new(ctx.with_control(control));
    assert_eq!(
        dispatch_json(cancelled, "auth.status", json!({}))
            .await
            .unwrap_err()
            .code,
        "cancelled"
    );
    assert!(
        dispatch_json(Arc::new(ctx), "auth.status", json!({}))
            .await
            .is_ok()
    );
}

#[test]
fn 报修列表目标可直接用于查看和提交评价() {
    use ubaa_core::facade::{RepairKind, RepairReviewTarget};
    let target = RepairReviewTarget {
        kind: RepairKind::Repair,
        bill_no: "fixture".into(),
        client_code: "test".into(),
    };
    let mut input =
        json!({"query":{"kind":target.kind,"start":"2026-01","end":"2026-02"},"target":target});
    for id in ["repair.review.show", "repair.review.submit"] {
        if id.ends_with("submit") {
            input["scores"] = json!({"attitude":5,"efficiency":5,"quality":5});
            input["content"] = json!("评价");
        }
        let schema = (find_by_id(id).unwrap().input_schema)();
        jsonschema::validator_for(&schema)
            .unwrap()
            .validate(&input)
            .unwrap();
    }
}
