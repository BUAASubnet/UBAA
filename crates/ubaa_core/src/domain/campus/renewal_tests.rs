use crate::facade::{
    LibraryLoan, LibraryLoanRenewRequest, LibraryLoanStatus, LibraryLoans, LibraryRenewStatus,
};
use chrono::NaiveDate;

fn loan(due: Option<&str>, times: Option<u32>) -> LibraryLoan {
    LibraryLoan {
        id: "loan-1".into(),
        title: "同名图书".into(),
        author: None,
        loan_date: None,
        due_date: due.map(str::to_owned),
        renew_times: times,
        can_renew_times: None,
        status: LibraryLoanStatus::Normal,
        location: None,
    }
}

#[test]
fn 借阅应还日只接受有效日期或完整的本地日期时间() {
    let leap = NaiveDate::from_ymd_opt(2028, 2, 29).unwrap();
    for text in ["2028-02-29", "2028-02-29 23:59:59"] {
        assert_eq!(loan(Some(text), None).due_day(), Some(leap));
    }
    for text in [
        "2026-02-29",
        "2028-2-29",
        "2028-02-29T01:02:03",
        "2028-02-29 24:01:00",
        "2028-02-29 12:30",
        "2028-02-29 23:00:00Z",
    ] {
        assert_eq!(loan(Some(text), None).due_day(), None, "{text}");
    }
}

#[test]
fn 续借只凭同一记录的日期延后或已续次数增加确认() {
    use LibraryRenewStatus::{Applied, Unchanged, Unknown};
    let before = LibraryLoanRenewRequest::from(&loan(Some("2026-12-01"), Some(1)));
    let later = NaiveDate::from_ymd_opt(2026, 12, 2).unwrap();
    for (date, times, status) in [
        (
            Some("2026-12-02 00:00:00"),
            None,
            Applied {
                due_date: Some(later),
            },
        ),
        (None, Some(2), Applied { due_date: None }),
        (Some("2026-12-01 23:59:59"), Some(1), Unchanged),
        (Some("2026-12-01"), None, Unknown),
        (Some("2026-12-01"), Some(0), Unknown),
        (Some("2026-11-30"), Some(1), Unknown),
        (Some("2026-12-99"), Some(1), Unknown),
        (None, Some(1), Unknown),
    ] {
        let after = LibraryLoans {
            entries: vec![loan(date, times)],
            total: 1,
        };
        assert_eq!(
            before.verify_readback(&after),
            status,
            "{date:?} / {times:?}"
        );
    }
    let unknown = LibraryLoanRenewRequest::from(&loan(None, None));
    let after = LibraryLoans {
        entries: vec![loan(Some("2026-12-02"), Some(1))],
        total: 1,
    };
    assert_eq!(unknown.verify_readback(&after), Unknown);
}

#[test]
fn 续借核对不认同名书或不完整与不唯一的记录() {
    let original = loan(Some("2026-12-01"), Some(1));
    let before = LibraryLoanRenewRequest::from(&original);
    let renewed = loan(Some("2026-12-02"), Some(2));
    let mut other = renewed.clone();
    other.id = "loan-2".into();
    let mut list = LibraryLoans {
        entries: vec![other],
        total: 1,
    };
    assert_eq!(before.verify_readback(&list), LibraryRenewStatus::Unknown);
    list.entries.push(original);
    list.total = 2;
    assert_eq!(before.verify_readback(&list), LibraryRenewStatus::Unchanged);
    list.entries[0] = renewed;
    assert_eq!(before.verify_readback(&list), LibraryRenewStatus::Unknown);
    list.entries.pop();
    assert_eq!(before.verify_readback(&list), LibraryRenewStatus::Unknown);
}
