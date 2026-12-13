use super::*;

fn exams(f: &Setup, entries: &[(&str, u64, Option<&str>)]) {
    let ctx = f.root.context();
    let mut repo = OfflineRepository::open(
        &f.root.0,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let ticket = repo
        .begin_read(CacheScope {
            route: ctx.route,
            query: CacheQuery::Exams { term: ctx.term },
        })
        .unwrap();
    let arranged = entries
        .iter()
        .enumerate()
        .map(|(i, &(course, day, start))| Exam {
            course_name: course.into(),
            exam_date: Some((f.request.from + Days::new(day)).to_string()),
            start_time: start.map(str::to_owned),
            end_time: start.map(|_| "17:00".into()),
            task_id: Some(format!("考试{i}")),
            ..Exam::default()
        })
        .collect();
    assert_eq!(
        repo.publish(
            &ticket,
            CachePayload::Exams(ExamArrangement {
                arranged,
                not_arranged: vec![]
            }),
            Utc::now().timestamp(),
            CacheCompleteness::Complete
        )
        .unwrap(),
        CachePublication::Stored
    );
}

#[tokio::test]
async fn named_later_subject_keeps_its_identity_but_must_finish_before_the_first_exam() {
    let mut f = Setup::new(Some(0));
    let day = f.request.from;
    school(&f, day + Days::new(1), 0);
    f.request.subjects = vec!["数据结构".into()];
    f.request.sessions = 2;
    f.request.preference = Preference::Later;
    let plan = f.tool.plan(f.request.clone()).await.unwrap();
    let cutoff = at(day + Days::new(1), "11:00").recurrence_id();
    assert_eq!(plan.result().state, StudyState::Ready);
    assert_eq!(plan.result().exam_start.as_ref(), Some(&cutoff));
    assert!(
        plan.result()
            .options
            .iter()
            .all(|o| o.course.as_deref() == Some("数据结构") && o.interval.end <= cutoff)
    );
    let tool = plan.select(Permission::Full, &[1]).await.unwrap();
    exams(
        &f,
        &[
            ("高等数学", 0, Some("10:00")),
            ("数据结构", 2, Some("11:00")),
        ],
    );
    assert_eq!(
        tool.call(&mut ToolContext::new(), tool.steps()[0].clone())
            .await,
        Err(ToolError::Clarify)
    );
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn two_named_subjects_can_both_be_scheduled_before_the_first_exam() {
    let mut f = Setup::new(Some(0));
    school(&f, f.request.from + Days::new(1), 0);
    f.request.subjects = vec!["高数".into(), "数据结构".into()];
    f.request.sessions = 2;
    let plan = f.tool.plan(f.request.clone()).await.unwrap();
    assert_eq!(plan.result().state, StudyState::Ready);
    assert_eq!(plan.result().course_count, 2);
    assert_eq!(plan.result().options[0].course.as_deref(), Some("高等数学"));
    assert_eq!(plan.result().options[1].course.as_deref(), Some("数据结构"));
    assert!(plan.select(Permission::Full, &[1, 2]).await.is_ok());
}

#[tokio::test]
async fn short_subject_requires_a_unique_course_and_is_rechecked_on_selection() {
    let mut f = Setup::new(Some(0));
    f.request.subjects = vec!["数学".into()];
    f.request.before_next_exam = false;
    f.request.sessions = 1;
    exams(
        &f,
        &[
            ("高等数学", 2, Some("11:00")),
            ("高等数学", 1, Some("09:00")),
        ],
    );
    let plan = f.tool.plan(f.request.clone()).await.unwrap();
    assert_eq!(plan.result().state, StudyState::Ready);
    assert_eq!(
        plan.result().options[0].deadline,
        Some(at(f.request.from + Days::new(1), "09:00").recurrence_id())
    );
    exams(
        &f,
        &[
            ("高等数学", 1, Some("09:00")),
            ("离散数学", 2, Some("11:00")),
        ],
    );
    assert!(matches!(
        plan.select(Permission::Full, &[1]).await,
        Err(ToolError::Clarify)
    ));
    let ambiguous = f.tool.plan(f.request.clone()).await.unwrap();
    assert_eq!(ambiguous.numbers().len(), 0);
    f.request.subjects = vec!["高等数学".into()];
    assert_eq!(
        f.tool.plan(f.request).await.unwrap().result().state,
        StudyState::Ready
    );
}

#[tokio::test]
async fn exam_without_clock_time_never_creates_an_invented_free_slot() {
    let f = Setup::new(Some(0));
    exams(&f, &[("高等数学", 1, None), ("数据结构", 2, Some("11:00"))]);
    let plan = f.tool.plan(f.request).await.unwrap();
    assert_eq!(plan.result().state, StudyState::Incomplete);
    assert_eq!(plan.numbers().len(), 0);
    assert_eq!(plan.result().exam_start, None);
}

#[tokio::test]
async fn all_courses_before_the_next_exam_includes_courses_without_their_own_exam() {
    let mut f = Setup::new(Some(0));
    f.request.all_courses = true;
    f.request.sessions = 2;
    let plan = f.tool.plan(f.request.clone()).await.unwrap();
    assert_eq!(plan.result().state, StudyState::Ready);
    assert_eq!(plan.result().course_count, 2);
    let cutoff = at(f.request.from + Days::new(1), "10:00").recurrence_id();
    assert!(
        plan.result()
            .options
            .iter()
            .all(|o| o.interval.end <= cutoff)
    );
    assert!(
        plan.result()
            .options
            .iter()
            .any(|o| o.course.as_deref() == Some("课程标题") && o.deadline.is_none())
    );
}
