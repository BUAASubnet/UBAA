use crate::api::client::BridgeErrorCode;
use crate::api::mirrors::CgyyReservationSelection;
use crate::api::write::{BridgeHangzhouCgyyReservationRequest, map_hangzhou_cgyy_request};
use crate::hangzhou_challenge::ChallengeStore;
use ubaa_core::facade::HangzhouCgyyCaptchaChallenge;

#[test]
fn hangzhou_bridge_accepts_the_full_core_selection_range() {
    let store = ChallengeStore::new();
    for (count, allowed) in [
        (0, false),
        (1, true),
        (2, true),
        (3, true),
        (48, true),
        (49, false),
    ] {
        let captcha = store
            .publish(
                store.begin(),
                HangzhouCgyyCaptchaChallenge {
                    token: "synthetic-token".into(),
                    secret_key: "synthetic-key".into(),
                    original_image_base64: "AQ==".into(),
                    jigsaw_image_base64: "Ag==".into(),
                },
            )
            .unwrap();
        let request = BridgeHangzhouCgyyReservationRequest {
            venue_site_id: 1,
            reservation_date: "2026-12-04".into(),
            selections: (1..=count)
                .map(|time_id| CgyyReservationSelection {
                    space_id: 5,
                    time_id,
                    venue_space_group_id: None,
                })
                .collect(),
            phone: "10000000000".into(),
            challenge_id: captcha.challenge_id,
            slider_offset_x: 37.0,
            tap_x: 200,
            tap_y: 400,
        };
        if count == 2 {
            let mut invalid = request.clone();
            invalid.phone.pop();
            assert_eq!(
                map_hangzhou_cgyy_request(&invalid, &store)
                    .unwrap_err()
                    .code,
                BridgeErrorCode::InvalidInput
            );
            invalid.phone.clone_from(&request.phone);
            invalid.selections[1].space_id += 1;
            assert_eq!(
                map_hangzhou_cgyy_request(&invalid, &store)
                    .unwrap_err()
                    .code,
                BridgeErrorCode::InvalidInput
            );
        }
        let result = map_hangzhou_cgyy_request(&request, &store);
        if allowed {
            let mapped = result.unwrap();
            assert_eq!(i32::try_from(mapped.selections.len()).unwrap(), count);
            assert_eq!(mapped.user_input.captcha_token, "synthetic-token");
        } else {
            assert_eq!(result.unwrap_err().code, BridgeErrorCode::InvalidInput);
        }
    }
}
