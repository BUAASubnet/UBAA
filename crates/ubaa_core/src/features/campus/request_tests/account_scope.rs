use super::*;
use crate::domain::{CampusArea, CampusPreference, StudentKind};

#[test]
fn 手动校区覆盖门户识别与学号分流() {
    block_on_test(async {
        let mut profile: serde_json::Value = serde_json::from_str(PROFILE).unwrap();
        profile["d"]["info"]["depart"] = json!("中法航空学院");
        let steps = vec![
            Step::json("/personal/frontend/data/info", profile.to_string()),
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
        let (mut client, scenario, _) = runtime(ConnectionMode::Direct, steps);
        *client.shared.campus_preference.lock().unwrap() = CampusPreference::Beijing;
        super::super::super::get_metrics(&mut client).await.unwrap();
        assert_eq!(client.cached_detected_campus(), Some(CampusArea::Hangzhou));
        assert!(scenario.lock().unwrap().steps.is_empty());

        let gateway = Step::html(
            HZ_GATEWAY,
            r#"ubaa({"error":"ok","user_name":"26060000","user_balance":1.5,"sum_bytes":0})"#,
        );
        let (mut client, scenario, _) = runtime(ConnectionMode::Direct, vec![gateway]);
        client.remember_account_name(Some("26060000"));
        *client.shared.campus_preference.lock().unwrap() = CampusPreference::Hangzhou;
        super::super::super::get_usage(&mut client).await.unwrap();
        assert!(scenario.lock().unwrap().steps.is_empty());
    });
}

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
