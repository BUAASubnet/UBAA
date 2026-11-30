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
