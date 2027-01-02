use ubaa_core::facade::{
    AccountKey, CacheError, CacheLimits, ConnectionMode, GradeScoreBaseline, GradeScoreEntry,
    OfflineCache, UbaaClient,
};

const ACCOUNT: &str = "0123456789abcdef0123456789abcdef";
const TERM: &str = "2026-2027-1";

fn baseline(term: &str, score: &str) -> GradeScoreBaseline {
    GradeScoreBaseline {
        term_code: term.into(),
        term_name: "合成独立学期".into(),
        scores: vec![GradeScoreEntry {
            key: "code:synthetic-grade-only".into(),
            course_name: Some("合成课程正文不得明文出现".into()),
            course_code: Some("synthetic-grade-only".into()),
            score: Some(score.into()),
        }],
    }
}

fn open(root: &std::path::Path, account: &str) -> UbaaClient {
    std::fs::create_dir_all(root).unwrap();
    let cache = OfflineCache::open(
        root,
        account,
        "合成账号",
        &AccountKey::from_bytes([19; 32]),
        CacheLimits {
            soft_bytes: 100_000,
            hard_bytes: 100_000,
        },
    )
    .unwrap();
    let client = UbaaClient::open(root).unwrap();
    client.bind_offline_cache(&cache).unwrap();
    client
}

#[test]
fn 成绩基线重开按账号路线学期隔离且磁盘无正文() {
    let root = super::test_root("grade-baseline-reopen");
    let cache = open(&root, ACCOUNT);
    let value = baseline(TERM, "synthetic-score-only");
    assert!(
        cache
            .update_grade_score_baseline(ConnectionMode::Direct, &value, None)
            .unwrap()
            .is_none()
    );
    drop(cache);
    let cache = open(&root, ACCOUNT);
    assert_eq!(
        cache
            .read_grade_score_baseline(ConnectionMode::Direct, TERM, None)
            .unwrap(),
        Some(value.clone())
    );
    assert!(
        cache
            .read_grade_score_baseline(ConnectionMode::WebVpn, TERM, None)
            .unwrap()
            .is_some()
    );
    assert!(
        cache
            .read_grade_score_baseline(ConnectionMode::Direct, "2026-2027-2", None)
            .unwrap()
            .is_none()
    );
    let another = open(&root, "abcdef0123456789abcdef0123456789");
    assert!(
        another
            .read_grade_score_baseline(ConnectionMode::Direct, TERM, None)
            .unwrap()
            .is_none()
    );
    drop(another);
    let before = cache
        .update_grade_score_baseline(ConnectionMode::Direct, &baseline(TERM, "90"), None)
        .unwrap();
    assert_eq!(before, Some(value));
    drop(cache);
    verify(&root);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 空集合非法字段与超限集合保留原基线() {
    let root = super::test_root("grade-baseline-failure");
    let cache = open(&root, ACCOUNT);
    let old = baseline(TERM, "80");
    cache
        .update_grade_score_baseline(ConnectionMode::Direct, &old, None)
        .unwrap();
    let mut empty = old.clone();
    empty.scores.clear();
    let mut invalid = old.clone();
    invalid.scores[0].key.clear();
    for value in [empty, invalid, baseline("unknown", "90")] {
        assert_eq!(
            cache.update_grade_score_baseline(ConnectionMode::Direct, &value, None),
            Err(CacheError::InvalidInput)
        );
    }
    let mut huge = old.clone();
    huge.scores = vec![huge.scores[0].clone(); 4097];
    assert_eq!(
        cache.update_grade_score_baseline(ConnectionMode::Direct, &huge, None),
        Err(CacheError::InvalidInput)
    );
    assert_eq!(
        cache
            .read_grade_score_baseline(ConnectionMode::Direct, TERM, None)
            .unwrap(),
        Some(old)
    );
    drop(cache);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 清理保留基线且退出后不能保存或用错误密钥读取() {
    let root = super::test_root("grade-baseline-lifecycle");
    let cache = open(&root, ACCOUNT);
    cache
        .update_grade_score_baseline(ConnectionMode::Direct, &baseline(TERM, "80"), None)
        .unwrap();
    assert!(
        OfflineCache::open(
            &root,
            ACCOUNT,
            "合成账号",
            &AccountKey::from_bytes([29; 32]),
            CacheLimits::default()
        )
        .is_err()
    );
    cache.clear_cache().unwrap();
    let next = open(&root, ACCOUNT);
    assert_eq!(
        next.read_grade_score_baseline(ConnectionMode::Direct, TERM, None)
            .unwrap(),
        Some(baseline(TERM, "80"))
    );
    OfflineCache::open(
        &root,
        ACCOUNT,
        "合成账号",
        &AccountKey::from_bytes([19; 32]),
        CacheLimits::default(),
    )
    .unwrap()
    .deactivate()
    .unwrap();
    assert_eq!(
        next.update_grade_score_baseline(ConnectionMode::Direct, &baseline(TERM, "90"), None),
        Err(CacheError::Inactive)
    );
    drop((cache, next));
    std::fs::remove_dir_all(root).unwrap();
}

fn verify(path: &std::path::Path) {
    for item in std::fs::read_dir(path).unwrap() {
        let path = item.unwrap().path();
        if path.is_dir() {
            verify(&path);
            continue;
        }
        let bytes = std::fs::read(path).unwrap();
        for text in [
            "synthetic-grade-only",
            "synthetic-score-only",
            "合成课程正文不得明文出现",
        ] {
            assert!(
                !bytes
                    .windows(text.len())
                    .any(|window| window == text.as_bytes())
            );
        }
    }
}

#[test]
fn 希冀取消关联按账号学期保存且清除缓存后仍可用() {
    let root = super::test_root("judge-link-override");
    let cache = open(&root, ACCOUNT);
    let id = "synthetic-judge-only";
    assert_eq!(
        cache.read_judge_overrides(TERM).unwrap(),
        Vec::<String>::new()
    );
    cache.set_judge_link(TERM, id, false).unwrap();
    let other = open(&root, "abcdef0123456789abcdef0123456789");
    assert_eq!(
        other.read_judge_overrides(TERM).unwrap(),
        Vec::<String>::new()
    );
    assert_eq!(
        cache.read_judge_overrides("2026-2027-2").unwrap(),
        Vec::<String>::new()
    );
    drop(cache);
    verify(&root);
    let cache = open(&root, ACCOUNT);
    assert_eq!(cache.read_judge_overrides(TERM).unwrap(), [id]);
    cache.set_judge_link(TERM, id, true).unwrap();
    assert_eq!(
        cache.read_judge_overrides(TERM).unwrap(),
        Vec::<String>::new()
    );
    cache.set_judge_link(TERM, id, false).unwrap();
    other.set_judge_link(TERM, id, false).unwrap();
    cache.clear_cache().unwrap();
    let next = open(&root, ACCOUNT);
    assert_eq!(next.read_judge_overrides(TERM).unwrap(), [id]);
    assert_eq!(other.read_judge_overrides(TERM).unwrap(), [id]);
    drop((next, cache, other));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 同账号同学期的学段基线隔离并保留旧记录() {
    use ubaa_core::facade::GradeBaselineDegree;
    let root = super::test_root("grade-baseline-degree");
    let client = open(&root, ACCOUNT);
    let route = ConnectionMode::Direct;
    let old = baseline(TERM, "75");
    client
        .update_grade_score_baseline(route, &old, None)
        .unwrap();

    let undergraduate = Some(GradeBaselineDegree::Undergraduate);
    let graduate = Some(GradeBaselineDegree::Graduate);
    let first = baseline(TERM, "89");
    let second = baseline(TERM, "95");
    assert_eq!(
        client
            .update_grade_score_baseline(route, &first, undergraduate)
            .unwrap(),
        None
    );
    client
        .update_grade_score_baseline(route, &second, graduate)
        .unwrap();
    assert_eq!(
        client
            .read_grade_score_baseline(route, TERM, undergraduate)
            .unwrap(),
        Some(first)
    );
    assert_eq!(
        client
            .read_grade_score_baseline(route, TERM, graduate)
            .unwrap(),
        Some(second)
    );
    assert_eq!(
        client.read_grade_score_baseline(route, TERM, None).unwrap(),
        Some(old)
    );
    let graduate_term = baseline("20261", "98");
    client
        .update_grade_score_baseline(route, &graduate_term, graduate)
        .unwrap();
    assert_eq!(
        client
            .read_grade_score_baseline(route, "20261", graduate)
            .unwrap(),
        Some(graduate_term)
    );
}

#[test]
fn 零成绩学期首次出分只通知一次() {
    use ubaa_core::facade::{GradeBaselineDegree, GradeData};
    let root = super::test_root("grade-first");
    let cache = open(&root, ACCOUNT);
    let empty = GradeScoreBaseline::undergraduate(
        TERM,
        "秋",
        &GradeData {
            term_code: TERM.into(),
            ..Default::default()
        },
    )
    .unwrap();
    let save = |b| {
        cache
            .compare_and_update_grade_baseline(
                ConnectionMode::Direct,
                b,
                GradeBaselineDegree::Undergraduate,
            )
            .unwrap()
    };
    assert!(save(empty).notice.is_none());
    let first = save(baseline(TERM, "90"));
    assert_eq!(first.changes().len(), 1);
    assert_eq!(first.changes()[0].old_score, None);
    assert_eq!(first.changes()[0].new_score.as_deref(), Some("90"));
    assert!(save(baseline(TERM, "90")).notice.is_none());
    drop(cache);
    std::fs::remove_dir_all(root).unwrap();
}
