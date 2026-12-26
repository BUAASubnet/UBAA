use super::*;
use crate::{cache::*, domain::agenda::*, domain::*};
use chrono::Duration;
fn t(raw: &str) -> AgendaTime {
    AgendaTime::new(raw.parse().unwrap())
}
fn d(raw: &str) -> chrono::NaiveDate {
    raw.parse().unwrap()
}
fn fixture() -> (Vec<CacheRecord>, SchoolAgendaContext) {
    let (records, now) = super::test_fixture::school_fixture();
    (
        records,
        SchoolAgendaContext {
            now,
            current_week: Some(Week {
                term: "synthetic-term".into(),
                serial_number: 11,
                cur_week: true,
                start_date: "2026-03-23".into(),
                end_date: "2026-03-29".into(),
                ..Default::default()
            }),
            ygdk: YgdkAgendaSettings::default(),
        },
    )
}
fn home(records: &[CacheRecord], context: &SchoolAgendaContext) -> Vec<SchoolAgendaItem> {
    project_school_agenda(records, context)
        .unwrap()
        .into_iter()
        .filter(|v| v.home_todo)
        .collect()
}
#[test]
fn home_fixture_preserves_mixed_order_navigation_and_exact_times() {
    let (records, ctx) = fixture();
    let rows = home(&records, &ctx);
    assert_eq!(
        rows.iter()
            .map(|v| v.key.source.as_str())
            .collect::<Vec<_>>(),
        ["bykc", "signin", "judge", "spoc", "cgyy", "exam", "ygdk"]
    );
    assert_eq!(
        rows[0].navigation,
        AgendaNavigation::Bykc { course_id: 101 }
    );
    assert_eq!(
        rows[2].navigation,
        AgendaNavigation::Judge {
            course_id: "j-c".into(),
            assignment_id: "j-a".into()
        }
    );
    assert_eq!(rows[2].status_label, "待完成");
    assert_eq!(
        rows[3].timing,
        AgendaTiming::Deadline(t("2026-03-24T12:30:00+08:00"))
    );
    assert_eq!(rows[5].subtitle, "合成考场 · 座位 12");
    assert_eq!(
        rows[6].timing,
        AgendaTiming::Deadline(t("2026-03-29T23:59:59+08:00"))
    );
    assert_eq!(rows[1].status_label, "状态待更新");
}
#[test]
fn spoc_subtitle_keeps_only_course_name_without_teachers() {
    let (mut records, ctx) = fixture();
    if let CachePayload::SpocAssignments(v) = &mut records[1].payload {
        v.assignments[0].teacher_name = Some("教师甲,教师乙,教师丙".into());
    }
    let spoc_row = home(&records, &ctx)
        .into_iter()
        .find(|v| v.key.source == "spoc")
        .unwrap();
    assert_eq!(spoc_row.subtitle, "合成课");

    if let CachePayload::SpocAssignments(v) = &mut records[1].payload {
        v.assignments[0].course_name = "   ".into();
    }
    let fallback_row = home(&records, &ctx)
        .into_iter()
        .find(|v| v.key.source == "spoc")
        .unwrap();
    assert_eq!(fallback_row.subtitle, "SPOC 作业");
}
#[test]
fn urgency_is_strictly_future_and_at_most_48_hours() {
    let now = t("2026-10-25T12:00:00+08:00");
    for (seconds, soon) in [
        (0, false),
        (1, true),
        (172_800, true),
        (172_801, false),
        (-1, false),
    ] {
        let time = AgendaTime::new(now.datetime + Duration::seconds(seconds));
        assert_eq!(AgendaTiming::Deadline(time).is_soon_at(now), soon);
        assert_eq!(
            AgendaTiming::Period {
                start: Some(time),
                end: None
            }
            .is_soon_at(now),
            soon
        );
    }
    assert!(
        !AgendaTiming::AllDay {
            from: d("2026-10-26"),
            to: d("2026-10-27")
        }
        .is_soon_at(now)
    );
    assert!(
        !AgendaTiming::Period {
            start: None,
            end: Some(now)
        }
        .is_soon_at(now)
    );
}
#[test]
fn bykc_room_boundaries_and_raw_cancellation_states_match_home() {
    let (mut records, ctx) = fixture();
    if let CachePayload::BykcChosen(v) = &mut records[0].payload {
        v.courses[0].course_end_date = Some("2026-03-24 12:00".into());
    }
    if let CachePayload::CgyyOrders(v) = &mut records[3].payload {
        v.content[0].reservation_end_date = Some("2026-03-24 12:00".into());
    }
    let rows = home(&records, &ctx);
    assert!(rows.iter().any(|v| v.key.source == "bykc"));
    assert!(!rows.iter().any(|v| v.key.source == "cgyy"));
    let all = project_school_agenda(&records, &ctx).unwrap();
    assert_eq!(
        all.iter()
            .find(|v| v.key.source == "bykc")
            .unwrap()
            .status_label,
        "进行中"
    );
    assert_eq!(
        all.iter()
            .find(|v| v.key.source == "cgyy")
            .unwrap()
            .status_label,
        "已结束"
    );
    let mut after_bykc = ctx.clone();
    after_bykc.now = t("2026-03-24T12:00:01+08:00");
    assert_eq!(
        project_school_agenda(&records, &after_bykc)
            .unwrap()
            .iter()
            .find(|v| v.key.source == "bykc")
            .unwrap()
            .status_label,
        "已结束"
    );
    for (status, check, expected_label) in [
        (Some(2), Some(2), "已取消"),
        (Some(1), Some(-1), "审批驳回"),
    ] {
        if let CachePayload::CgyyOrders(v) = &mut records[3].payload {
            v.content[0].reservation_end_date = Some("2026-03-24 15:00".into());
            v.content[0].order_status = status;
            v.content[0].check_status = check;
        }
        assert!(!home(&records, &ctx).iter().any(|v| v.key.source == "cgyy"));
        let cgyy = project_school_agenda(&records, &ctx)
            .unwrap()
            .into_iter()
            .find(|v| v.key.source == "cgyy")
            .unwrap();
        assert_eq!(
            cgyy.upstream_status,
            SchoolAgendaStatus::Cgyy {
                order_status: status,
                check_status: check
            }
        );
        assert_eq!(cgyy.status_label, expected_label);
    }
}
#[test]
fn signin_today_and_ten_minute_window_never_restore_write_authority() {
    let (mut records, ctx) = fixture();
    let original = records[4].clone();
    for (start, end, status, visible, expected_label) in [
        ("12:10", "13:00", Some(0), true, Some("状态待更新")),
        ("12:11", "13:00", Some(0), false, None),
        ("11:00", "12:00", Some(0), true, Some("状态待更新")),
        ("11:00", "11:59", Some(0), false, None),
        ("11:00", "12:00", Some(1), true, Some("已签到")),
        ("12:10", "13:00", Some(1), true, Some("已签到")),
        ("12:11", "13:00", Some(1), false, None),
        ("11:00", "11:59", Some(1), false, None),
        ("12:05", "13:00", None, false, None),
        ("25:00", "26:00", Some(0), false, None),
    ] {
        records[4] = original.clone();
        if let CachePayload::SigninToday(v) = &mut records[4].payload {
            v[0].class_begin_time = start.into();
            v[0].class_end_time = end.into();
            v[0].sign_status = status;
        }
        assert_eq!(
            home(&records, &ctx)
                .iter()
                .any(|v| v.key.source == "signin"),
            visible,
            "{start}–{end}，状态 {status:?}"
        );
        let rows = project_home_agenda(&home_reads(&records), &ctx, None).unwrap();
        let signin = rows.iter().find_map(|row| match &row.item {
            AgendaEntryItem::School(item) if item.key.source == "signin" => Some(item),
            AgendaEntryItem::School(_) | AgendaEntryItem::Local(_) => None,
        });
        assert_eq!(
            signin.map(|item| item.status_label.as_str()),
            expected_label,
            "{start}–{end}，状态 {status:?}"
        );
    }
    records[4] = original;
    records[4].scope.query = CacheQuery::SigninToday {
        date: "20260323".into(),
    };
    assert!(
        !home(&records, &ctx)
            .iter()
            .any(|v| v.key.source == "signin")
    );
}
#[test]
fn spoc_and_judge_use_status_and_deadline_without_progress_inference() {
    let (mut records, ctx) = fixture();
    for (status, start, due, visible) in [
        (
            SpocSubmissionStatus::Unsubmitted,
            None,
            "2026-03-24 12:01",
            true,
        ),
        (
            SpocSubmissionStatus::Submitted,
            None,
            "2026-03-24 12:01",
            false,
        ),
        (
            SpocSubmissionStatus::Unknown,
            None,
            "2026-03-24 12:01",
            false,
        ),
        (
            SpocSubmissionStatus::Unsubmitted,
            Some("2026-03-24 12:01"),
            "2026-03-24 13:00",
            false,
        ),
        (
            SpocSubmissionStatus::Unsubmitted,
            None,
            "2026-03-24 12:00",
            false,
        ),
        (
            SpocSubmissionStatus::Unsubmitted,
            None,
            "2026-03-99 12:00",
            false,
        ),
    ] {
        if let CachePayload::SpocAssignments(v) = &mut records[1].payload {
            v.assignments[0].submission_status = status;
            v.assignments[0].start_time = start.map(str::to_string);
            v.assignments[0].due_time = Some(due.into());
        }
        assert_eq!(
            home(&records, &ctx).iter().any(|v| v.key.source == "spoc"),
            visible
        );
    }
    for (status, visible) in [
        (JudgeSubmissionStatus::Partial, true),
        (JudgeSubmissionStatus::Unsubmitted, true),
        (JudgeSubmissionStatus::Submitted, false),
        (JudgeSubmissionStatus::Unknown, false),
    ] {
        if let CachePayload::JudgeSummaries(v) = &mut records[2].payload {
            v[0].submission_status = status;
            v[0].submitted_count = 999;
        }
        assert_eq!(
            home(&records, &ctx).iter().any(|v| v.key.source == "judge"),
            visible
        );
    }
}
#[test]
fn exam_arrangement_unknown_time_and_strict_end_boundary() {
    let (mut records, mut ctx) = fixture();
    if let CachePayload::Exams(v) = &mut records[5].payload {
        let base = v.arranged[0].clone();
        v.arranged = [
            ("明天考试", "2026-03-25", Some("09:00"), Some("11:00")),
            ("已结束", "2026-03-24", Some("08:00"), Some("10:00")),
            ("进行中", "2026-03-24", Some("11:00"), Some("13:00")),
            ("日期错误", "2026-02-30", Some("13:00"), Some("15:00")),
            ("时间待定", "2026-03-26", None, None),
        ]
        .into_iter()
        .map(|(title, date, start, end)| Exam {
            course_name: title.into(),
            task_id: Some(title.into()),
            exam_date: Some(date.into()),
            start_time: start.map(str::to_string),
            end_time: end.map(str::to_string),
            ..base.clone()
        })
        .collect();
        v.not_arranged.push(Exam {
            course_name: "未安排".into(),
            ..base
        });
    }
    let rows = home(&records, &ctx)
        .into_iter()
        .filter(|v| v.key.source == "exam")
        .collect::<Vec<_>>();
    assert_eq!(
        rows.iter().map(|v| v.title.as_str()).collect::<Vec<_>>(),
        ["进行中", "明天考试", "时间待定"]
    );
    assert_eq!(rows[0].status_label, "考试中");
    assert_eq!(rows[1].status_label, "待考试");
    assert_eq!(rows[2].status_label, "待考试");
    assert!(matches!(rows[2].timing, AgendaTiming::AllDay { .. }));
    let all_exams = project_school_agenda(&records, &ctx)
        .unwrap()
        .into_iter()
        .filter(|v| v.key.source == "exam")
        .collect::<Vec<_>>();
    assert_eq!(
        all_exams
            .iter()
            .find(|v| v.title == "已结束")
            .unwrap()
            .status_label,
        "已结束"
    );
    ctx.now = t("2026-03-24T13:00:00+08:00");
    assert!(home(&records, &ctx).iter().any(|v| v.title == "进行中"));
    assert_eq!(
        project_school_agenda(&records, &ctx)
            .unwrap()
            .iter()
            .find(|v| v.title == "进行中")
            .unwrap()
            .status_label,
        "考试中"
    );
    ctx.now = t("2026-03-24T13:00:01+08:00");
    assert!(!home(&records, &ctx).iter().any(|v| v.title == "进行中"));
    assert_eq!(
        project_school_agenda(&records, &ctx)
            .unwrap()
            .iter()
            .find(|v| v.title == "进行中")
            .unwrap()
            .status_label,
        "已结束"
    );
    ctx.now = t("2026-03-26T23:59:01+08:00");
    assert_eq!(
        project_school_agenda(&records, &ctx)
            .unwrap()
            .iter()
            .find(|v| v.title == "时间待定")
            .unwrap()
            .status_label,
        "已结束"
    );
}
#[test]
fn ygdk_preferences_thresholds_and_partial_evidence_match_home() {
    let (records, ctx) = fixture();
    for number in [10, 11, 14, 15] {
        let mut ctx = ctx.clone();
        ctx.current_week.as_mut().unwrap().serial_number = number;
        assert_eq!(
            home(&records, &ctx).iter().any(|v| v.key.source == "ygdk"),
            (11..=14).contains(&number)
        );
    }
    for settings in [
        YgdkAgendaSettings {
            enabled: false,
            ..Default::default()
        },
        YgdkAgendaSettings {
            week_done: true,
            ..Default::default()
        },
        YgdkAgendaSettings {
            term_done: true,
            ..Default::default()
        },
    ] {
        let mut ctx = ctx.clone();
        ctx.ygdk = settings;
        assert!(!home(&records, &ctx).iter().any(|v| v.key.source == "ygdk"));
    }
    for (week, term, complete) in [
        (None, 15, true),
        (Some(4), 15, true),
        (Some(3), 16, true),
        (Some(0), 0, false),
    ] {
        let mut records = records.clone();
        if let CachePayload::YgdkOverview(v) = &mut records[6].payload {
            v.summary.week_count = week;
            v.summary.term_count = term;
        }
        records[6].completeness = if complete {
            CacheCompleteness::Complete
        } else {
            CacheCompleteness::Partial
        };
        assert!(!home(&records, &ctx).iter().any(|v| v.key.source == "ygdk"));
    }
}
#[test]
fn equal_times_keep_source_order_and_wrong_views_are_not_sources() {
    let (mut records, ctx) = fixture();
    if let CachePayload::SpocAssignments(v) = &mut records[1].payload {
        v.assignments[0].due_time = Some("2026-03-24 12:20".into());
    }
    records.reverse();
    let rows = home(&records, &ctx);
    let tasks = rows
        .iter()
        .filter(|v| ["spoc", "judge"].contains(&v.key.source.as_str()))
        .map(|v| v.key.source.as_str())
        .collect::<Vec<_>>();
    assert_eq!(tasks, ["spoc", "judge"]);
    for r in &mut records {
        if matches!(r.scope.query, CacheQuery::BykcChosen) {
            r.scope.query = CacheQuery::ScheduleTerms;
        }
    }
    assert!(!home(&records, &ctx).iter().any(|v| v.key.source == "bykc"));
}
#[test]
fn exam_fractional_end_uses_existing_finish_rule_without_inventing_known_endpoint() {
    let (mut records, mut ctx) = fixture();
    if let CachePayload::Exams(v) = &mut records[5].payload {
        v.arranged[0].exam_date = Some("2026-03-24".into());
        v.arranged[0].end_time = Some("13:00:00.500".into());
    }
    ctx.now = t("2026-03-24T13:00:01+08:00");
    assert!(!home(&records, &ctx).iter().any(|v| v.key.source == "exam"));
}
#[test]
fn old_ygdk_period_and_non_ascii_time_cannot_become_current_reminders() {
    let (mut records, ctx) = fixture();
    if let CacheQuery::YgdkOverviewPeriod { week_start, .. } = &mut records[6].scope.query {
        *week_start = "2026-03-16".into();
    }
    assert!(!home(&records, &ctx).iter().any(|v| v.key.source == "ygdk"));
    if let CachePayload::SpocAssignments(v) = &mut records[1].payload {
        v.assignments[0].due_time = Some("٢٠٢٦-٠٣-٢٥ ١٢:٣٠".into());
    }
    assert!(!home(&records, &ctx).iter().any(|v| v.key.source == "spoc"));
}
#[test]
fn signin_key_survives_time_changes_and_exam_occurrence_key_tracks_time() {
    let (mut records, ctx) = fixture();
    let before = project_school_agenda(&records, &ctx).unwrap();
    if let CachePayload::Exams(v) = &mut records[5].payload {
        v.arranged[0].start_time = Some("10:00".into());
    }
    if let CachePayload::SigninToday(v) = &mut records[4].payload {
        v[0].class_begin_time = "12:00".into();
    }
    let after = project_school_agenda(&records, &ctx).unwrap();
    assert_eq!(
        before
            .iter()
            .find(|v| v.key.source == "signin")
            .unwrap()
            .key,
        after.iter().find(|v| v.key.source == "signin").unwrap().key
    );
    assert_ne!(
        before.iter().find(|v| v.key.source == "exam").unwrap().key,
        after.iter().find(|v| v.key.source == "exam").unwrap().key
    );
}

#[test]
fn exams_sharing_a_task_id_keep_separate_dates_and_keys() {
    let (mut records, ctx) = fixture();
    if let CachePayload::Exams(v) = &mut records[5].payload {
        let mut second = v.arranged[0].clone();
        second.exam_date = Some("2026-03-26".into());
        v.arranged.push(second);
    }
    let exams = home(&records, &ctx)
        .into_iter()
        .filter(|v| v.key.source == "exam")
        .collect::<Vec<_>>();
    assert_eq!(exams.len(), 2);
    assert_ne!(exams[0].key, exams[1].key);
}
#[test]
fn conflicting_stable_keys_are_not_arbitrarily_merged() {
    let (mut records, ctx) = fixture();
    if let CachePayload::SpocAssignments(v) = &mut records[1].payload {
        let mut second = v.assignments[0].clone();
        second.submission_status = SpocSubmissionStatus::Submitted;
        v.assignments.push(second);
    }
    assert!(
        !project_school_agenda(&records, &ctx)
            .unwrap()
            .iter()
            .any(|v| v.key.source == "spoc")
    );
}
#[test]
fn exam_with_unknown_start_sorts_at_midnight_without_inventing_start() {
    let (mut records, ctx) = fixture();
    if let CachePayload::Exams(v) = &mut records[5].payload {
        v.arranged[0].exam_date = Some("2026-03-24".into());
        v.arranged[0].start_time = None;
        v.arranged[0].end_time = Some("12:00".into());
    }
    let items = home(&records, &ctx);
    assert_eq!(items[0].key.source, "exam");
    assert_eq!(
        items[0].timing,
        AgendaTiming::Period {
            start: None,
            end: Some(t("2026-03-24T12:00:00+08:00"))
        }
    );
    assert!(!items[0].timing.is_soon_at(ctx.now));
}

#[test]
fn home_reopened_submission_keeps_local_intent() {
    let (mut records, ctx) = fixture();
    for record in &mut records {
        if let CachePayload::SpocAssignments(v) = &mut record.payload {
            v.assignments[0].submission_status = SpocSubmissionStatus::Submitted;
        }
    }
    let dir = super::tests::root();
    let store = AgendaStore::open(&dir, "0123456789abcdef0123456789abcdef").unwrap();
    let school = project_school_agenda(&records, &ctx).unwrap();
    let key = school
        .iter()
        .find(|v| v.key.source == "spoc")
        .unwrap()
        .key
        .clone();
    store
        .set_overlay(
            SchoolAgendaOverlay {
                key,
                completed_at: None,
                completion_override: true,
                hidden: false,
                note: None,
                updated_at: ctx.now,
                deleted_at: None,
                locally_modified: true,
            },
            ctx.now,
        )
        .unwrap();
    let reads = records
        .iter()
        .filter_map(|r| match &r.payload {
            CachePayload::SpocAssignments(v) => Some(HomeAgendaRead::Spoc(v.assignments.clone())),
            _ => None,
        })
        .collect::<Vec<_>>();
    let rows = project_home_agenda(&reads, &ctx, Some(&store)).unwrap();
    assert!(rows.iter().any(
        |v| matches!(&v.item, AgendaEntryItem::School(s) if s.key.source == "spoc") && !v.completed
    ));
}

pub(crate) fn home_reads(records: &[CacheRecord]) -> Vec<HomeAgendaRead> {
    records
        .iter()
        .filter_map(|r| {
            Some(match (&r.scope.query, &r.payload) {
                (_, CachePayload::BykcChosen(v)) => HomeAgendaRead::Bykc(v.courses.clone()),
                (_, CachePayload::SpocAssignments(v)) => {
                    HomeAgendaRead::Spoc(v.assignments.clone())
                }
                (_, CachePayload::JudgeSummaries(v)) => HomeAgendaRead::Judge(v.clone()),
                (_, CachePayload::CgyyOrders(v)) => HomeAgendaRead::Cgyy(v.content.clone()),
                (CacheQuery::SigninToday { date }, CachePayload::SigninToday(v)) => {
                    HomeAgendaRead::Signin {
                        date: chrono::NaiveDate::parse_from_str(date, "%Y%m%d").unwrap(),
                        classes: v.clone(),
                        fresh: false,
                    }
                }
                (CacheQuery::Exams { term }, CachePayload::Exams(v)) => HomeAgendaRead::Exam {
                    term: term.clone(),
                    exams: v.arranged.clone(),
                },
                (_, CachePayload::YgdkOverview(v)) => HomeAgendaRead::Ygdk(v.clone()),
                _ => return None,
            })
        })
        .collect()
}
#[test]
fn online_home_signin_rows_require_the_inclusive_qr_window() {
    let (records, ctx) = fixture();
    let CachePayload::SigninToday(classes) = &records[4].payload else {
        unreachable!();
    };
    for (start, end, status, visible) in [
        ("12:11", "13:00", Some(0), false),
        ("12:10", "13:00", Some(0), true),
        ("11:00", "12:00", Some(0), true),
        ("11:00", "11:59", Some(0), false),
        ("12:11", "13:00", Some(1), false),
        ("12:10", "13:00", Some(1), true),
        ("11:00", "12:00", Some(1), true),
        ("11:00", "11:59", Some(1), false),
        ("11:00", "13:00", None, false),
        ("", "13:00", Some(0), false),
        ("11:00", "25:00", Some(1), false),
        ("12:05", "12:00", Some(1), false),
    ] {
        let mut class = classes[0].clone();
        class.class_begin_time = start.into();
        class.class_end_time = end.into();
        class.sign_status = status;
        let rows = project_home_agenda(
            &[HomeAgendaRead::Signin {
                date: ctx.now.datetime.date_naive(),
                fresh: true,
                classes: vec![class],
            }],
            &ctx,
            None,
        )
        .unwrap();
        assert_eq!(
            rows.len(),
            usize::from(visible),
            "{start}–{end}，状态 {status:?}"
        );
        if let Some(row) = rows.first() {
            let AgendaEntryItem::School(item) = &row.item else {
                unreachable!();
            };
            assert_eq!(
                item.status_label,
                if status == Some(1) {
                    "已签到"
                } else {
                    "未签到"
                }
            );
        }
    }
}

#[test]
fn home_reads_match_seven_sources_without_cache_and_preserve_progressive_order() {
    let (records, ctx) = fixture();
    let expected = home(&records, &ctx);
    let reads = home_reads(&records);
    let rows = project_home_agenda(&reads, &ctx, None).unwrap();
    assert_eq!(
        rows.iter()
            .map(|v| match &v.item {
                AgendaEntryItem::School(v) => v.clone(),
                AgendaEntryItem::Local(_) => unreachable!(),
            })
            .collect::<Vec<_>>(),
        expected
    );
    let mut reversed = reads.clone();
    reversed.reverse();
    assert_eq!(project_home_agenda(&reversed, &ctx, None).unwrap(), rows);
    for read in reads {
        assert!(
            project_home_agenda(&[read], &ctx, None)
                .unwrap()
                .iter()
                .all(|v| rows.contains(v))
        );
    }
}
#[test]
fn home_local_completed_hidden_deleted_and_reopened_keep_upstream_status() {
    let (records, ctx) = fixture();
    let reads = home_reads(&records);
    let root = super::tests::root();
    let store = AgendaStore::open(&root, super::tests::ACCOUNT).unwrap();
    let original = project_home_agenda(&reads, &ctx, None).unwrap();
    for completed in [true, false] {
        let AgendaEntryItem::School(item) = &original[0].item else {
            unreachable!()
        };
        store
            .set_overlay(
                SchoolAgendaOverlay {
                    key: item.key.clone(),
                    completed_at: completed.then_some(ctx.now),
                    completion_override: true,
                    hidden: !completed,
                    note: None,
                    updated_at: ctx.now,
                    deleted_at: None,
                    locally_modified: true,
                },
                ctx.now,
            )
            .unwrap();
        assert_eq!(
            project_home_agenda(&reads, &ctx, Some(&store))
                .unwrap()
                .len(),
            original.len() - 1
        );
        store.clear_overlay(&item.key, ctx.now).unwrap();
        assert_eq!(
            project_home_agenda(&reads, &ctx, Some(&store)).unwrap(),
            original
        );
    }
    store.deactivate().unwrap();
    assert_eq!(
        project_home_agenda(&reads, &ctx, Some(&store)),
        Err(CacheError::Inactive)
    );
    assert_eq!(project_home_agenda(&[], &ctx, None).unwrap(), []);
}

#[test]
fn home_projects_local_tasks_events_undated_far_future_and_sorts_with_school() {
    let (_, ctx) = fixture();
    let now = t("2026-03-24T12:00:00+08:00");
    let ctx = SchoolAgendaContext { now, ..ctx };
    let root = super::tests::root();
    let store = AgendaStore::open(&root, super::tests::ACCOUNT).unwrap();

    let make_task = |title: &str, due: Option<&str>| {
        AgendaItem::new(
            AgendaContent {
                kind: AgendaKind::Task,
                title: title.into(),
                location: None,
                notes: None,
                color: None,
                start: None,
                end: None,
                all_day: false,
                due: due.map(t),
                course_key: None,
                course_name: None,
            },
            now,
        )
    };
    let make_event = |title: &str, start: &str, end: &str| {
        AgendaItem::new(
            AgendaContent {
                kind: AgendaKind::Event,
                title: title.into(),
                location: None,
                notes: None,
                color: None,
                start: Some(t(start)),
                end: Some(t(end)),
                all_day: false,
                due: None,
                course_key: None,
                course_name: None,
            },
            now,
        )
    };

    // 1. 今天截止的自建待办，应排在明天截止的学校作业前面
    store
        .create(make_task("今天待办", Some("2026-03-24T18:00:00+08:00")))
        .unwrap();
    // 2. 60 天后截止的远期自建待办，应被包含
    store
        .create(make_task("远期待办", Some("2026-05-23T20:00:00+08:00")))
        .unwrap();
    // 3. 无日期自建待办，应被包含且排在所有有时间事项之后
    store.create(make_task("无日期待办", None)).unwrap();
    // 4. 已过期和已完成待办，应被排除
    store
        .create(make_task("已过期待办", Some("2026-03-24T12:00:00+08:00")))
        .unwrap();
    let mut done_task = make_task("已完成待办", Some("2026-03-25T10:00:00+08:00"));
    done_task
        .completions
        .insert("2026-03-25T10:00:00+08:00".into(), Some(now));
    store.create(done_task).unwrap();
    // 5. 未来 8 天内自建日程包含，第 8 天及以后排除
    store
        .create(make_event(
            "近期日程",
            "2026-03-26T09:00:00+08:00",
            "2026-03-26T10:00:00+08:00",
        ))
        .unwrap();
    store
        .create(make_event(
            "第8天日程",
            "2026-04-01T09:00:00+08:00",
            "2026-04-01T10:00:00+08:00",
        ))
        .unwrap();
    // 6. 重复待办：8 天内无未完成实例时，取未来 1 年内最早的一个实例
    let mut recurring_far = make_task("每周远期重复待办", Some("2026-04-10T10:00:00+08:00"));
    recurring_far.rrule = Some("FREQ=WEEKLY;COUNT=5".into());
    store.create(recurring_far).unwrap();

    // 学校待办：明天截止
    let spoc = HomeAgendaRead::Spoc(vec![SpocAssignmentSummary {
        course_id: "c1".into(),
        course_name: "高等数学".into(),
        teacher_name: None,
        assignment_id: "a1".into(),
        title: "明天学校作业".into(),
        start_time: None,
        due_time: Some("2026-03-25 12:00".into()),
        score: None,
        submission_status: SpocSubmissionStatus::Unsubmitted,
        submission_status_text: "未提交".into(),
    }]);

    let rows = project_home_agenda(&[spoc], &ctx, Some(&store)).unwrap();
    let titles: Vec<&str> = rows.iter().map(AgendaEntry::title).collect();
    assert_eq!(
        titles,
        vec![
            "今天待办",
            "明天学校作业",
            "近期日程",
            "每周远期重复待办",
            "远期待办",
            "无日期待办",
        ]
    );
}

#[test]
fn home_recurring_task_prefers_near_window_and_falls_back_to_next_year() {
    let (_, ctx) = fixture();
    let now = t("2026-03-24T12:00:00+08:00");
    let ctx = SchoolAgendaContext { now, ..ctx };
    let root = super::tests::root();
    let store = AgendaStore::open(&root, super::tests::ACCOUNT).unwrap();

    // 8 天内有多个实例时全部保留 8 天内的未完成未截止实例
    let mut near_task = AgendaItem::new(
        AgendaContent {
            kind: AgendaKind::Task,
            title: "每日打卡待办".into(),
            location: None,
            notes: None,
            color: None,
            start: None,
            end: None,
            all_day: false,
            due: Some(t("2026-03-24T10:00:00+08:00")),
            course_key: None,
            course_name: None,
        },
        now,
    );
    near_task.rrule = Some("FREQ=DAILY;COUNT=4".into());
    // 25 日已完成，24 日已过期，应剩 26、27 两条
    near_task
        .completions
        .insert("2026-03-25T10:00:00+08:00".into(), Some(now));
    store.create(near_task).unwrap();

    let rows = project_home_agenda(&[], &ctx, Some(&store)).unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(
        rows.iter()
            .map(|r| r.sort_time().unwrap())
            .collect::<Vec<_>>(),
        vec![
            t("2026-03-26T10:00:00+08:00"),
            t("2026-03-27T10:00:00+08:00"),
        ]
    );
}
