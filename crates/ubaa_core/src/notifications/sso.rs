//! 普通 SSO 在内存中轮询，认证和业务水位只在授权复核通过后一起落库。
use super::{
    Alert, CacheError, CacheResult, ClientOptions, NotificationGrant, RuntimeMode,
    SeededGradeBaseline, Sources, SsoPollGrant, UbaaClient, UpdateGate, query,
};
use crate::{
    account::AccountId,
    cache::{CacheCompleteness, GradeBaselineDegree, GradeScoreBaseline},
    domain::ConnectionMode,
    error::{ErrorCode, Result, UbaaError},
    facade::{
        CredentialProvider, GradeScoreNotice, JudgeScanOutcome, SpocScanOutcome,
        app_service::ClientAppService,
    },
    session::{MemorySessionStore, SessionSnapshot, SessionStore},
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    sync::Arc,
};
use zeroize::Zeroizing;

struct NotificationSessionStore(MemorySessionStore);
impl SessionStore for NotificationSessionStore {
    fn allows_background_isolated(&self) -> bool {
        true
    }
    fn load(&self) -> Result<SessionSnapshot> {
        self.0.load()
    }
    fn revision(&self) -> Result<u64> {
        self.0.revision()
    }
    fn compare_exchange(&self, expected: u64, next: Option<&SessionSnapshot>) -> Result<bool> {
        if next.is_some_and(|s| s.ibuaa.is_some()) {
            return Err(UbaaError::invalid_input("后台通知仅允许普通 SSO 会话"));
        }
        self.0.compare_exchange(expected, next)
    }
}

struct GrantCredentials {
    username: String,
    password: Zeroizing<String>,
    allow_ocr: bool,
}
impl CredentialProvider for GrantCredentials {
    fn password(&self, username: &str) -> Option<Zeroizing<String>> {
        self.username
            .eq_ignore_ascii_case(username)
            .then(|| self.password.clone())
    }
    fn allows_ocr(&self) -> bool {
        self.allow_ocr
    }
}

#[derive(Default, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(super) struct SsoAuthState {
    pub credential_hash: [u8; 32],
    pub circuit_open_until_ms: Option<i64>,
    pub circuit_notified: bool,
    pub consecutive_transient_failures: u32,
    pub next_retry_after_ms: i64,
}

impl SsoAuthState {
    fn backoff(&mut self, account: &AccountId, now: i64) {
        let delay = (15 * 60_000_i64) << self.consecutive_transient_failures.min(3);
        let digest = Sha256::new()
            .chain_update(account.as_str())
            .chain_update(now.to_be_bytes())
            .finalize();
        let jitter = i64::from(u16::from_be_bytes([digest[0], digest[1]])) % 30_000;
        self.next_retry_after_ms = now.saturating_add(delay + jitter);
        self.consecutive_transient_failures = self.consecutive_transient_failures.saturating_add(1);
    }
}

#[derive(Clone, Default, Deserialize)]
pub(super) struct SsoState {
    pub auth: Option<SsoAuthState>,
    pub session: Option<SessionSnapshot>,
    pub grades: Option<Vec<SeededGradeBaseline>>,
    #[serde(default)]
    pub seeded_generation: u64,
    pub spoc: Option<BTreeMap<String, BTreeSet<String>>>,
    pub judge: Option<BTreeSet<(String, String)>>,
}
impl PartialEq for SsoState {
    fn eq(&self, other: &Self) -> bool {
        // SessionCoordinator 对每次会话变更（含业务 Cookie）推进总修订号。
        self.session.as_ref().map(|s| s.revision) == other.session.as_ref().map(|s| s.revision)
            && self.auth == other.auth
            && self.grades == other.grades
            && self.seeded_generation == other.seeded_generation
            && self.spoc == other.spoc
            && self.judge == other.judge
    }
}
impl Eq for SsoState {}

#[derive(Serialize, Deserialize)]
pub(crate) struct GradeEvent {
    pub degree: GradeBaselineDegree,
    pub baseline: GradeScoreBaseline,
    pub notice: GradeScoreNotice,
}

pub(super) struct Grades {
    pub degree: GradeBaselineDegree,
    pub route: ConnectionMode,
    pub terms: Vec<GradeScoreBaseline>,
}
#[derive(Default)]
pub(super) struct Observation {
    pub grades: Option<Grades>,
    pub spoc: Option<SpocScanOutcome>,
    pub judge: Option<JudgeScanOutcome>,
}

async fn grades(client: &UbaaClient) -> Result<Grades> {
    let overview = client.grades_overview().await.map_err(|e| e.error)?;
    if overview.data.graduate {
        return Ok(Grades {
            degree: GradeBaselineDegree::Graduate,
            route: overview.resolution.mode,
            terms: GradeScoreBaseline::graduate_terms(&overview.data),
        });
    }
    let terms = client.schedule_terms().await.map_err(|e| e.error)?.data;
    let term = terms
        .iter()
        .find(|t| t.selected)
        .or_else(|| terms.iter().max_by_key(|t| &t.item_code))
        .ok_or_else(|| UbaaError::upstream_changed("未取得成绩学期"))?;
    let data = client.grades(&term.item_code).await.map_err(|e| e.error)?;
    let baseline = GradeScoreBaseline::undergraduate(&term.item_code, &term.item_name, &data.data)
        .map_err(|_| UbaaError::upstream_changed("成绩学期不匹配"))?;
    Ok(Grades {
        degree: GradeBaselineDegree::Undergraduate,
        route: data.resolution.mode,
        terms: vec![baseline],
    })
}

fn login_rejected(e: &UbaaError) -> bool {
    matches!(
        e.code,
        ErrorCode::InvalidCredentials | ErrorCode::PasswordRiskConfirmationFailed
    ) || e.is_captcha_required()
        || e.auth_diagnostic().is_some_and(|d| d.reason.is_some())
}

pub(super) async fn observe(
    client: &UbaaClient,
    g: &SsoPollGrant,
    out: &mut Observation,
) -> Result<()> {
    client.remember_account_username(g.username.trim());
    if let Some(preference) = g.campus_preference {
        client.set_campus_preference(preference);
    }
    // 每个来源走自己的 Auto 路线。登录被拒绝后立即停止，业务源局部失败保留其他完整结果。
    let mut transient = None;
    let mut record = |e: UbaaError| {
        if login_rejected(&e) || e.code == ErrorCode::UpdateRequired {
            return Err(e);
        }
        if e.is_transient_transport_error() {
            transient = Some(e);
        }
        Ok(())
    };
    if g.grades_enabled {
        match grades(client).await {
            Ok(v) => out.grades = Some(v),
            Err(e) => record(e)?,
        }
    }
    if g.coursework_enabled {
        match client.scan_spoc_observed(None).await {
            Ok(v) => out.spoc = Some(v.data),
            Err(e) => record(e.error)?,
        }
        match client.scan_judge_list_only().await {
            Ok(v) => out.judge = Some(v.data),
            Err(e) => record(e.error)?,
        }
    }
    transient.map_or(Ok(()), Err)
}

fn coursework<T: Ord>(
    seen: &mut BTreeSet<T>,
    ids: impl Iterator<Item = T>,
    judge: bool,
    alerts: &mut Vec<Alert>,
) {
    let before = seen.len();
    seen.extend(ids);
    let count = seen.len() - before;
    if count >= 3 {
        alerts.push(Alert::Homework { judge, count });
    } else {
        alerts.extend((0..count).map(|_| Alert::Homework { judge, count: 1 }));
    }
}

impl SsoState {
    pub(super) fn seed_grades(&mut self, grant: &NotificationGrant, pending: &[GradeEvent]) {
        let Some(g) = grant.sso.as_ref().filter(|g| g.enabled && g.grades_enabled) else {
            return;
        };
        let refresh = grant.grant_generation > self.seeded_generation;
        for seed in g.seed_grade_baselines.iter().filter(|s| s.baseline.valid()) {
            let terms = self.grades.get_or_insert_default();
            let matches =
                |degree, code: &str| degree == seed.degree && code == seed.baseline.term_code;
            if let Some(term) = terms
                .iter_mut()
                .find(|b| matches(b.degree, &b.baseline.term_code))
            {
                if refresh
                    && !pending
                        .iter()
                        .any(|e| matches(e.degree, &e.baseline.term_code))
                {
                    term.baseline.merge_scores(&seed.baseline, |_| true);
                }
            } else {
                terms.push(seed.clone());
            }
        }
        self.seeded_generation = grant.grant_generation;
    }

    fn apply(&mut self, observation: Observation, alerts: &mut Vec<Alert>) -> Vec<GradeEvent> {
        let mut events = Vec::new();
        if let Some(grades) = observation.grades {
            for baseline in grades.terms.into_iter().filter(GradeScoreBaseline::valid) {
                let terms = self.grades.get_or_insert_default();
                if let Some(old) = terms.iter_mut().find(|b| {
                    b.degree == grades.degree && b.baseline.term_code == baseline.term_code
                }) {
                    if let Some(notice) = baseline.compare_with(Some(&old.baseline), grades.route) {
                        events.push(GradeEvent {
                            degree: grades.degree,
                            baseline: baseline.clone(),
                            notice,
                        });
                    }
                    old.baseline = baseline;
                } else {
                    terms.push(SeededGradeBaseline {
                        degree: grades.degree,
                        baseline,
                    });
                }
            }
            if !events.is_empty() {
                alerts.push(Alert::Grades);
            }
        }
        if let Some(scan) = observation.spoc {
            let terms = self.spoc.get_or_insert_default();
            let ids = scan.data.assignments.into_iter().map(|a| a.assignment_id);
            if let Some(seen) = terms.get_mut(&scan.data.term_code) {
                coursework(seen, ids, false, alerts);
            } else {
                terms.insert(scan.data.term_code, ids.collect());
            }
        }
        if let Some(scan) = observation.judge {
            let ids = scan
                .summaries
                .into_iter()
                .map(|a| (a.course_id, a.assignment_id));
            if let Some(seen) = &mut self.judge {
                coursework(seen, ids, true, alerts);
            } else {
                self.judge = Some(ids.collect());
            }
        }
        events
    }
}

pub(super) async fn poll(
    sources: &dyn Sources,
    grant: &NotificationGrant,
    state: &mut SsoState,
    gate: Option<UpdateGate>,
    allow_ocr: bool,
    now: i64,
    deadline: tokio::time::Instant,
) -> CacheResult<(Vec<Alert>, Vec<GradeEvent>)> {
    let mut alerts = Vec::new();
    let active = grant
        .sso
        .as_ref()
        .filter(|g| g.enabled && !g.username.trim().is_empty() && !g.password.is_empty());
    if !active.is_some_and(|g| g.grades_enabled) {
        state.grades = None;
    }
    if !active.is_some_and(|g| g.coursework_enabled) {
        state.spoc = None;
        state.judge = None;
    }
    let Some(g) = active.filter(|g| g.grades_enabled || g.coursework_enabled) else {
        state.session = None;
        return Ok((alerts, Vec::new()));
    };
    let username = g.username.trim();
    let hash: [u8; 32] = Sha256::new()
        .chain_update(username)
        .chain_update([0])
        .chain_update(g.password.as_bytes())
        .finalize()
        .into();
    let auth = state.auth.get_or_insert_default();
    if hash != auth.credential_hash {
        *auth = SsoAuthState {
            credential_hash: hash,
            ..Default::default()
        };
        state.session = None;
    }
    if auth.circuit_open_until_ms.is_some_and(|end| now < end) || now < auth.next_retry_after_ms {
        return Ok((alerts, Vec::new()));
    }
    let allow_ocr = allow_ocr && g.allow_ocr && cfg!(feature = "ocr");
    let sessions = Arc::new(NotificationSessionStore(MemorySessionStore::from_snapshot(
        state.session.take().unwrap_or_default(),
    )));
    let options = ClientOptions {
        mode: RuntimeMode::BackgroundIsolated,
        sessions: sessions.clone(),
        route_pin: None,
        enable_ibuaa: false,
        credentials: Some(Arc::new(GrantCredentials {
            username: username.to_owned(),
            password: g.password.clone(),
            allow_ocr,
        })),
        app_service: gate.map(|gate| ClientAppService::BackgroundReadOnly(Arc::new(gate))),
    };
    let mut observed = Observation::default();
    let result = query(deadline, sources.sso(options, g, &mut observed)).await;
    let snapshot = sessions.load().map_err(|_| CacheError::Unavailable)?;
    state.session = (snapshot.revision != 0).then_some(snapshot);
    // 残页和失败子项既不推进水位，也不能作为恢复登录的成功证据。
    observed.spoc = observed.spoc.filter(|scan| scan.complete);
    observed.judge = observed.judge.filter(|scan| {
        scan.completeness == CacheCompleteness::Complete && scan.failed_subscopes.is_empty()
    });
    let succeeded =
        observed.grades.is_some() || observed.spoc.is_some() || observed.judge.is_some();
    match result {
        Err(e) if e.is_captcha_required() && !allow_ocr => (),
        Err(e) if login_rejected(&e) => {
            auth.circuit_open_until_ms = Some(now.saturating_add(24 * 3_600_000));
            if !auth.circuit_notified {
                alerts.push(Alert::SsoPaused);
                auth.circuit_notified = true;
            }
        }
        Err(e) if !succeeded && e.is_transient_transport_error() => {
            auth.backoff(&grant.account_id, now);
        }
        Ok(()) if succeeded => {
            *auth = SsoAuthState {
                credential_hash: hash,
                ..Default::default()
            }
        }
        _ => (),
    }
    let events = state.apply(observed, &mut alerts);
    Ok((alerts, events))
}
