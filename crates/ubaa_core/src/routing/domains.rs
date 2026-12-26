//! 纯内存域名软路由表（`TTL = 900s`，不写 `domain_routes.json`）与直连白名单。

use std::collections::BTreeMap;
use std::sync::Mutex;
use std::time::Duration;

use crate::domain::ReadonlyFeature;
use crate::time::RealTimestamp;

/// 同一域名临时偏好 `WebVPN` 的纯内存 TTL（15 分钟）。
pub(crate) const DOMAIN_ROUTE_TTL: Duration = Duration::from_mins(15);

/// 明确不走 `WebVPN` 的直连域名清单；`print.lib.buaa.edu.cn` 保留 `WebVPN` 能力。
pub(crate) const DIRECT_ONLY_DOMAINS: &[&str] = &[
    "space.lib.buaa.edu.cn",
    "bhpan.buaa.edu.cn",
    "10.60.0.100",
    "hzsso.buaa.edu.cn",
    "221.12.169.12",
    "hzsm.buaa.edu.cn",
];

/// 校外已知直接走 `WebVPN` 的高概率内网业务域名。
pub(crate) const OFF_CAMPUS_WEBVPN_DOMAINS: &[&str] = &[
    "uc.buaa.edu.cn",
    "judge.buaa.edu.cn",
    "iclass.buaa.edu.cn",
    "i.buaa.edu.cn",
    crate::features::health_cloud::HOST,
    "icw.buaa.edu.cn",
    "chaxun.icw.buaa.edu.cn",
];

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum RouteTarget {
    User,
    CloudPrint,
    Bhpan,
    Authentication,
    #[cfg(any(test, feature = "test-support"))]
    ConnectionRecovery,
    HangzhouCgyy,
    Feature(ReadonlyFeature),
}

/// 纯内存域名软路由表，不读写磁盘文件。
#[derive(Default)]
pub(crate) struct DomainRoutes {
    entries: Mutex<BTreeMap<String, DomainRoute>>,
}

struct DomainRoute {
    remembered_at: RealTimestamp,
    webvpn_ready: bool,
}

impl DomainRoutes {
    #[must_use]
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn prefers_webvpn(
        &self,
        target: RouteTarget,
        now: RealTimestamp,
        include_pending_recovery: bool,
    ) -> bool {
        let target_domains = domains_for(target);
        if target_domains.is_empty()
            || target_domains
                .iter()
                .any(|domain| is_direct_only_domain(domain))
        {
            return false;
        }
        let mut guard = self
            .entries
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        guard.retain(|_, entry| !entry.remembered_at.is_expired_at(now, DOMAIN_ROUTE_TTL));
        target_domains.iter().any(|domain| {
            guard
                .get(*domain)
                .is_some_and(|entry| include_pending_recovery || entry.webvpn_ready)
        })
    }

    pub(crate) fn remember(&self, domain: &str, now: RealTimestamp, webvpn_ready: bool) {
        if !is_allowed_domain(domain) || is_direct_only_domain(domain) {
            return;
        }
        let mut guard = self
            .entries
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        guard.retain(|_, entry| !entry.remembered_at.is_expired_at(now, DOMAIN_ROUTE_TTL));
        guard.insert(
            domain.to_ascii_lowercase(),
            DomainRoute {
                remembered_at: now,
                webvpn_ready,
            },
        );
    }

    pub(crate) fn clear(&self) {
        let mut guard = self
            .entries
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        guard.clear();
    }

    pub(crate) fn forget_target(&self, target: RouteTarget) {
        let mut entries = self
            .entries
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        for domain in domains_for(target) {
            entries.remove(*domain);
        }
    }

    pub(crate) fn forget(&self, domain: &str) {
        let mut guard = self
            .entries
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        guard.remove(&domain.to_ascii_lowercase());
    }
}

#[must_use]
pub(crate) fn is_direct_only_domain(host: &str) -> bool {
    DIRECT_ONLY_DOMAINS
        .iter()
        .any(|candidate| host.eq_ignore_ascii_case(candidate))
}

#[must_use]
pub(crate) fn is_direct_only_target(target: RouteTarget) -> bool {
    match target {
        RouteTarget::Bhpan
        | RouteTarget::HangzhouCgyy
        | RouteTarget::Feature(ReadonlyFeature::Library) => true,
        #[cfg(any(test, feature = "test-support"))]
        RouteTarget::ConnectionRecovery => false,
        RouteTarget::User
        | RouteTarget::CloudPrint
        | RouteTarget::Authentication
        | RouteTarget::Feature(
            ReadonlyFeature::Portal
            | ReadonlyFeature::Network
            | ReadonlyFeature::Finance
            | ReadonlyFeature::Dormitory
            | ReadonlyFeature::Ihome
            | ReadonlyFeature::HealthCloud
            | ReadonlyFeature::Bykc
            | ReadonlyFeature::Cgyy
            | ReadonlyFeature::LibBook
            | ReadonlyFeature::Ygdk
            | ReadonlyFeature::Signin
            | ReadonlyFeature::Schedule
            | ReadonlyFeature::Exam
            | ReadonlyFeature::Grades
            | ReadonlyFeature::Classroom
            | ReadonlyFeature::Spoc
            | ReadonlyFeature::SpocClassroom
            | ReadonlyFeature::Judge
            | ReadonlyFeature::Evaluation
            | ReadonlyFeature::Repair,
        ) => false,
    }
}

#[must_use]
pub(crate) fn off_campus_prefers_webvpn(target: RouteTarget) -> bool {
    #[cfg(any(test, feature = "test-support"))]
    if matches!(target, RouteTarget::ConnectionRecovery) {
        return true;
    }
    domains_for(target)
        .iter()
        .any(|domain| OFF_CAMPUS_WEBVPN_DOMAINS.contains(domain))
}

#[must_use]
pub(crate) fn is_allowed_domain(domain: &str) -> bool {
    matches!(
        domain.to_ascii_lowercase().as_str(),
        "icw.buaa.edu.cn"
            | "chaxun.icw.buaa.edu.cn"
            | "uc.buaa.edu.cn"
            | "byxt.buaa.edu.cn"
            | "gsmis.buaa.edu.cn"
            | "app.buaa.edu.cn"
            | "spoc.buaa.edu.cn"
            | "yjapi.msa.buaa.edu.cn"
            | "classroom.msa.buaa.edu.cn"
            | "judge.buaa.edu.cn"
            | "iclass.buaa.edu.cn"
            | "i.buaa.edu.cn"
            | "10.212.28.38"
            | "ygdk.buaa.edu.cn"
            | "booking.lib.buaa.edu.cn"
            | "print.lib.buaa.edu.cn"
            | "bykc.buaa.edu.cn"
            | "cgyy.buaa.edu.cn"
            | "it.buaa.edu.cn"
            | "zfw.buaa.edu.cn"
            | "gy.buaa.edu.cn"
            | "shsd.buaa.edu.cn"
            | "xylktsd.buaa.edu.cn"
            | "repair.buaa.edu.cn"
    )
}

#[must_use]
pub(crate) fn domains_for(target: RouteTarget) -> &'static [&'static str] {
    match target {
        RouteTarget::User => &["uc.buaa.edu.cn"],
        RouteTarget::CloudPrint => &[crate::features::cloud_print::HOST],
        RouteTarget::Bhpan => &["bhpan.buaa.edu.cn"],
        RouteTarget::HangzhouCgyy => &["hzsso.buaa.edu.cn", "hzsm.buaa.edu.cn"],
        #[cfg(any(test, feature = "test-support"))]
        RouteTarget::ConnectionRecovery => &[],
        RouteTarget::Authentication => &[],
        RouteTarget::Feature(feature) => match feature {
            ReadonlyFeature::Schedule | ReadonlyFeature::Exam => {
                &["byxt.buaa.edu.cn", "gsmis.buaa.edu.cn"]
            }
            ReadonlyFeature::Grades => &[
                "byxt.buaa.edu.cn",
                "gsmis.buaa.edu.cn",
                "app.buaa.edu.cn",
                "it.buaa.edu.cn",
            ],
            ReadonlyFeature::Classroom => &["app.buaa.edu.cn"],
            ReadonlyFeature::Spoc | ReadonlyFeature::Evaluation => &["spoc.buaa.edu.cn"],
            ReadonlyFeature::SpocClassroom => &[
                "spoc.buaa.edu.cn",
                "yjapi.msa.buaa.edu.cn",
                "classroom.msa.buaa.edu.cn",
            ],
            ReadonlyFeature::Judge => &["judge.buaa.edu.cn"],
            ReadonlyFeature::Signin => &["iclass.buaa.edu.cn"],
            ReadonlyFeature::Ihome => &["i.buaa.edu.cn"],
            ReadonlyFeature::HealthCloud => &[crate::features::health_cloud::HOST],
            ReadonlyFeature::Ygdk => &["ygdk.buaa.edu.cn", "app.buaa.edu.cn"],
            ReadonlyFeature::LibBook => &["booking.lib.buaa.edu.cn"],
            ReadonlyFeature::Library => &["space.lib.buaa.edu.cn"],
            ReadonlyFeature::Bykc => &["bykc.buaa.edu.cn"],
            ReadonlyFeature::Cgyy => &["cgyy.buaa.edu.cn"],
            ReadonlyFeature::Portal => &["it.buaa.edu.cn"],
            ReadonlyFeature::Network => &["zfw.buaa.edu.cn"],
            ReadonlyFeature::Finance => &["icw.buaa.edu.cn", "chaxun.icw.buaa.edu.cn"],
            ReadonlyFeature::Dormitory => &[
                "app.buaa.edu.cn",
                "gy.buaa.edu.cn",
                "shsd.buaa.edu.cn",
                "xylktsd.buaa.edu.cn",
            ],
            ReadonlyFeature::Repair => &["repair.buaa.edu.cn"],
        },
    }
}
