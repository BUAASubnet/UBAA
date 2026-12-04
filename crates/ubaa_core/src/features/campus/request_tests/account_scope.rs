use super::*;
use crate::domain::{CampusArea, StudentKind};

#[test]
fn 门户指标读取顺带写入学段与校区() {
    block_on_test(async {
        let steps = vec![
            Step::json("/personal/frontend/data/info", PROFILE),
            Step::json("/personal/frontend/data/items?type=personal_data", ITEMS),
            details("fixture-net-id", json!(1), "元"),
            Step::json(
                "/buaa/frontend/card/balance",
                r#"{"e":0,"d":{"value":"2","unit":"元"}}"#,
            ),
            details("fixture-mail-id", json!(0), ""),
            details("fixture-book-id", json!(0), ""),
            details("fixture-cloud-id", json!(1), "G"),
        ];
        let (mut client, _, _) = runtime(ConnectionMode::Direct, steps);
        super::super::super::get_metrics(&mut client).await.unwrap();
        assert_eq!(
            client.feature_state().cached_academic_identity(),
            Some(StudentKind::Undergraduate)
        );
        assert_eq!(
            client.feature_state().cached_detected_campus(),
            Some(CampusArea::Beijing)
        );
    });
}

#[test]
fn 门户资料使用学号或缺字段时的登录账号识别校区() {
    block_on_test(async {
        for (school_id, account, expected) in [
            (None, "ZY2657001", CampusArea::Hangzhou),
            (Some("SY2306001"), "ZY2657001", CampusArea::Beijing),
        ] {
            let mut info = json!({"identity":" 硕士研究生 ","depart":"中法工程师学院"});
            if let Some(school_id) = school_id {
                info["xgh"] = json!(school_id);
            }
            let steps = vec![Step::json(
                "/personal/frontend/data/info",
                json!({"e":0,"d":{"info":info}}).to_string(),
            )];
            let (mut client, scenario, _) = runtime(ConnectionMode::Direct, steps);
            client.remember_account_name(Some(account));
            let profile = super::super::super::get_profile(&mut client).await.unwrap();
            assert_eq!(profile.identity, "硕士研究生");
            assert_eq!(profile.department, "中法工程师学院");
            let state = client.feature_state();
            assert_eq!(
                state.cached_academic_identity(),
                Some(StudentKind::Graduate)
            );
            assert_eq!(state.cached_detected_campus(), Some(expected));
            assert!(scenario.lock().unwrap().steps.is_empty());
        }
    });
}
