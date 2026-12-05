use super::*;

#[test]
fn 借阅重新激活后仍被拒绝只清借阅业务_cookie() {
    block_on_test(async {
        let list = format!("{LIB_LIST}?page=1&pageSize=20");
        let steps = vec![
            Step {
                status: 401,
                ..Step::json(&list, "")
            },
            Step {
                cookie: Some("meta-opac.session=fixture-loan; Path=/meta-local; Secure".into()),
                ..Step::html(LIB_ENTRY, "<html>图书馆</html>")
            },
            Step {
                status: 403,
                ..Step::json(&list, "")
            },
        ];
        let (mut client, scenario, store) = runtime(ConnectionMode::Direct, steps);
        client
            .set_scoped_cookie(
                "meta-opac.session=fixture-old; Path=/meta-local; Secure",
                LIB_ENTRY,
            )
            .unwrap();
        client.refresh_authentication(&mut || {}).unwrap();
        let error = crate::features::campus::current_loans(&mut client)
            .await
            .unwrap_err();
        assert_eq!(error.code, crate::error::ErrorCode::AuthenticationRequired);
        assert!(error.is_business_authentication());
        assert!(
            client
                .cookie_value("meta-opac.session", &list)
                .unwrap()
                .is_none()
        );
        assert_eq!(
            client.cookie_value("CASTGC", LIB_SSO).unwrap().as_deref(),
            Some("fixture-sso")
        );
        assert!(scenario.lock().unwrap().steps.is_empty());
        drop(client);
        let mut reopened = ClientRuntime::new(
            ConnectionMode::Direct,
            Transport(Arc::clone(&scenario)),
            store,
        )
        .unwrap();
        assert!(
            reopened
                .cookie_value("meta-opac.session", &list)
                .unwrap()
                .is_none()
        );
    });
}

#[test]
fn 借阅两类业务_cookie正常淘汰() {
    block_on_test(async {
        let list = format!("{LIB_LIST}?page=1&pageSize=20");
        let steps = vec![
            Step {
                status: 401,
                ..Step::json(&list, "")
            },
            Step::html(LIB_ENTRY, "<html>图书馆</html>"),
            Step {
                status: 403,
                ..Step::json(&list, "")
            },
        ];
        let (mut client, scenario, store) = runtime(ConnectionMode::Direct, steps);
        let cookies = [
            ("meta-opac.session", "fixture-loan"),
            ("_zte_sid_", "fixture-zte"),
        ];
        for (name, value) in cookies {
            client
                .set_scoped_cookie(
                    &format!("{name}={value}; Path=/meta-local; Secure"),
                    LIB_ENTRY,
                )
                .unwrap();
        }
        client.refresh_authentication(&mut || {}).unwrap();
        drop(client);

        let reopen = || {
            ClientRuntime::new(
                ConnectionMode::Direct,
                Transport(scenario.clone()),
                store.clone(),
            )
            .unwrap()
        };
        let mut client = reopen();
        for (name, value) in cookies {
            assert_eq!(
                client.cookie_value(name, &list).unwrap().as_deref(),
                Some(value)
            );
        }
        let error = crate::features::campus::current_loans(&mut client)
            .await
            .unwrap_err();
        assert!(error.is_business_authentication());
        assert!(scenario.lock().unwrap().steps.is_empty());

        let assert_evicted = |client: &mut ClientRuntime, stage| {
            for (name, _) in cookies {
                assert_eq!(
                    client.cookie_value(name, &list).unwrap(),
                    None,
                    "{stage}仍保留 {name}"
                );
            }
            assert_eq!(
                client.cookie_value("CASTGC", LIB_SSO).unwrap().as_deref(),
                Some("fixture-sso"),
                "{stage}应保留主会话 Cookie"
            );
        };
        assert_evicted(&mut client, "二次拒绝后");
        drop(client);
        assert_evicted(&mut reopen(), "重开后");
    });
}

#[test]
fn 借阅引导只接受嵌套图书馆入口的统一认证服务() {
    block_on_test(async {
        let mut expired = Step::json(&format!("{LIB_LIST}?page=1&pageSize=20"), "");
        expired.status = 401;
        let steps = vec![
            expired,
            Step::redirect(
                LIB_ENTRY,
                "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fit.buaa.edu.cn%2Fhome%2F",
            ),
        ];
        let (mut client, scenario, _) = runtime(ConnectionMode::Direct, steps);
        assert!(
            super::super::super::current_loans(&mut client)
                .await
                .is_err()
        );
        assert_eq!(scenario.lock().unwrap().requests.len(), 2);
    });
}
