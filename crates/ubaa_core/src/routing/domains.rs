//! 纯内存域名软路由表（`TTL = 900s`，不写 `domain_routes.json`）与直连白名单。

use std::collections::BTreeMap;
use std::sync::Mutex;
use std::time::Duration;

use crate::domain::ReadonlyFeature;
use crate::time::RealTimestamp;

/// 同一域名临时偏好 `WebVPN` 的纯内存 TTL（15 分钟）。
pub(crate) const DOMAIN_ROUTE_TTL: Duration = Duration::from_mins(15);

/// 单个域名的软路由策略。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum DomainRoutePolicy {
    /// 支持自动软路由（默认直连，必要时允许切换至 `WebVPN` 并记忆）。
    Auto,
    /// 明确不走 `WebVPN` 的直连域名。
    DirectOnly,
    /// 校外已知直接优先走 `WebVPN` 的高概率内网业务域名。
    OffCampusWebvpn,
}

/// 全部已知校园域名的单一软路由策略声明表。
///
/// `print.lib.buaa.edu.cn` 保留 `WebVPN` 能力，归类为 [`DomainRoutePolicy::Auto`]。
pub(crate) const DOMAIN_POLICIES: &[(&str, DomainRoutePolicy)] = &[
    // DirectOnly
    ("imap.buaa.edu.cn", DomainRoutePolicy::DirectOnly),
    ("smtp.buaa.edu.cn", DomainRoutePolicy::DirectOnly),
    ("mail.buaa.edu.cn", DomainRoutePolicy::DirectOnly),
    ("space.lib.buaa.edu.cn", DomainRoutePolicy::DirectOnly),
    ("bhpan.buaa.edu.cn", DomainRoutePolicy::DirectOnly),
    ("10.60.0.100", DomainRoutePolicy::DirectOnly),
    ("hzsso.buaa.edu.cn", DomainRoutePolicy::DirectOnly),
    ("221.12.169.12", DomainRoutePolicy::DirectOnly),
    ("hzsm.buaa.edu.cn", DomainRoutePolicy::DirectOnly),
    // OffCampusWebvpn
    ("uc.buaa.edu.cn", DomainRoutePolicy::OffCampusWebvpn),
    ("judge.buaa.edu.cn", DomainRoutePolicy::OffCampusWebvpn),
    ("iclass.buaa.edu.cn", DomainRoutePolicy::OffCampusWebvpn),
    ("i.buaa.edu.cn", DomainRoutePolicy::OffCampusWebvpn),
    (
        crate::features::health_cloud::HOST,
        DomainRoutePolicy::OffCampusWebvpn,
    ),
    ("icw.buaa.edu.cn", DomainRoutePolicy::OffCampusWebvpn),
    ("chaxun.icw.buaa.edu.cn", DomainRoutePolicy::OffCampusWebvpn),
    // Auto
    ("byxt.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("gsmis.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("app.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("spoc.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("yjapi.msa.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("classroom.msa.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("ygdk.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("booking.lib.buaa.edu.cn", DomainRoutePolicy::Auto),
    (crate::features::cloud_print::HOST, DomainRoutePolicy::Auto),
    ("bykc.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("cgyy.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("it.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("zfw.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("gy.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("shsd.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("xylktsd.buaa.edu.cn", DomainRoutePolicy::Auto),
    ("repair.buaa.edu.cn", DomainRoutePolicy::Auto),
];

const OFF_CAMPUS_WEBVPN_DOMAIN_COUNT: usize = {
    let mut count = 0;
    let mut index = 0;
    while index < DOMAIN_POLICIES.len() {
        if matches!(DOMAIN_POLICIES[index].1, DomainRoutePolicy::OffCampusWebvpn) {
            count += 1;
        }
        index += 1;
    }
    count
};

const OFF_CAMPUS_WEBVPN_DOMAIN_LIST: [&str; OFF_CAMPUS_WEBVPN_DOMAIN_COUNT] = {
    let mut domains = [""; OFF_CAMPUS_WEBVPN_DOMAIN_COUNT];
    let mut index = 0;
    let mut out = 0;
    while index < DOMAIN_POLICIES.len() {
        if matches!(DOMAIN_POLICIES[index].1, DomainRoutePolicy::OffCampusWebvpn) {
            domains[out] = DOMAIN_POLICIES[index].0;
            out += 1;
        }
        index += 1;
    }
    domains
};

/// 校外已知直接走 `WebVPN` 的高概率内网业务域名（编译期派生自 [`DOMAIN_POLICIES`]）。
pub(crate) const OFF_CAMPUS_WEBVPN_DOMAINS: &[&str] = &OFF_CAMPUS_WEBVPN_DOMAIN_LIST;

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
        if !is_allowed_domain(domain) {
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
pub(crate) fn domain_policy(host: &str) -> Option<DomainRoutePolicy> {
    DOMAIN_POLICIES
        .iter()
        .find_map(|(candidate, policy)| host.eq_ignore_ascii_case(candidate).then_some(*policy))
}

#[must_use]
pub(crate) fn is_direct_only_domain(host: &str) -> bool {
    domain_policy(host) == Some(DomainRoutePolicy::DirectOnly)
}

#[must_use]
pub(crate) fn is_direct_only_target(target: RouteTarget) -> bool {
    domains_for(target)
        .iter()
        .any(|domain| is_direct_only_domain(domain))
}

#[must_use]
pub(crate) fn off_campus_prefers_webvpn(target: RouteTarget) -> bool {
    #[cfg(any(test, feature = "test-support"))]
    if matches!(target, RouteTarget::ConnectionRecovery) {
        return true;
    }
    domains_for(target)
        .iter()
        .any(|domain| domain_policy(domain) == Some(DomainRoutePolicy::OffCampusWebvpn))
}

#[must_use]
pub(crate) fn is_allowed_domain(domain: &str) -> bool {
    matches!(
        domain_policy(domain),
        Some(DomainRoutePolicy::Auto | DomainRoutePolicy::OffCampusWebvpn)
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

#[cfg(test)]
mod tests {
    use std::collections::BTreeSet;

    use super::*;

    const ALL_READONLY_FEATURES: &[ReadonlyFeature] = &[
        ReadonlyFeature::Portal,
        ReadonlyFeature::Network,
        ReadonlyFeature::Finance,
        ReadonlyFeature::Dormitory,
        ReadonlyFeature::Ihome,
        ReadonlyFeature::HealthCloud,
        ReadonlyFeature::Bykc,
        ReadonlyFeature::Cgyy,
        ReadonlyFeature::LibBook,
        ReadonlyFeature::Library,
        ReadonlyFeature::Ygdk,
        ReadonlyFeature::Signin,
        ReadonlyFeature::Schedule,
        ReadonlyFeature::Exam,
        ReadonlyFeature::Grades,
        ReadonlyFeature::Classroom,
        ReadonlyFeature::Spoc,
        ReadonlyFeature::SpocClassroom,
        ReadonlyFeature::Judge,
        ReadonlyFeature::Evaluation,
        ReadonlyFeature::Repair,
    ];

    fn all_route_targets() -> Vec<RouteTarget> {
        let mut targets = vec![
            RouteTarget::User,
            RouteTarget::CloudPrint,
            RouteTarget::Bhpan,
            RouteTarget::Authentication,
            RouteTarget::ConnectionRecovery,
            RouteTarget::HangzhouCgyy,
        ];
        targets.extend(
            ALL_READONLY_FEATURES
                .iter()
                .copied()
                .map(RouteTarget::Feature),
        );
        targets
    }

    // 编译期穷举守卫：新增 ReadonlyFeature 或 RouteTarget 变体时必须同步更新上方测试列表。
    fn assert_exhaustive_feature(feature: ReadonlyFeature) {
        match feature {
            ReadonlyFeature::Portal
            | ReadonlyFeature::Network
            | ReadonlyFeature::Finance
            | ReadonlyFeature::Dormitory
            | ReadonlyFeature::Ihome
            | ReadonlyFeature::HealthCloud
            | ReadonlyFeature::Bykc
            | ReadonlyFeature::Cgyy
            | ReadonlyFeature::LibBook
            | ReadonlyFeature::Library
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
            | ReadonlyFeature::Repair => {}
        }
    }

    fn assert_exhaustive_target(target: RouteTarget) {
        match target {
            RouteTarget::User
            | RouteTarget::CloudPrint
            | RouteTarget::Bhpan
            | RouteTarget::Authentication
            | RouteTarget::ConnectionRecovery
            | RouteTarget::HangzhouCgyy => {}
            RouteTarget::Feature(feature) => assert_exhaustive_feature(feature),
        }
    }

    #[test]
    fn domain_policies_are_unique_lowercase_and_cover_all_route_targets() {
        let mut seen = BTreeSet::new();
        let mut expected_off_campus = Vec::new();
        for &(domain, policy) in DOMAIN_POLICIES {
            assert!(!domain.is_empty(), "DOMAIN_POLICIES 包含空域名");
            assert_eq!(
                domain,
                domain.to_ascii_lowercase(),
                "DOMAIN_POLICIES 中的域名必须为小写: {domain}"
            );
            assert!(
                seen.insert(domain),
                "DOMAIN_POLICIES 中存在重复域名: {domain}"
            );

            let upper = domain.to_ascii_uppercase();
            assert_eq!(domain_policy(&upper), Some(policy));
            let direct_only = policy == DomainRoutePolicy::DirectOnly;
            assert_eq!(is_direct_only_domain(domain), direct_only, "{domain}");
            assert_eq!(is_direct_only_domain(&upper), direct_only, "{domain}");
            assert_eq!(is_allowed_domain(domain), !direct_only, "{domain}");
            assert_eq!(is_allowed_domain(&upper), !direct_only, "{domain}");

            if policy == DomainRoutePolicy::OffCampusWebvpn {
                expected_off_campus.push(domain);
            }
        }

        assert_eq!(OFF_CAMPUS_WEBVPN_DOMAINS, expected_off_campus.as_slice());

        for target in all_route_targets() {
            assert_exhaustive_target(target);
            for &domain in domains_for(target) {
                assert_eq!(
                    domain,
                    domain.to_ascii_lowercase(),
                    "domains_for({target:?}) 返回了非小写域名: {domain}"
                );
                assert!(
                    domain_policy(domain).is_some(),
                    "domains_for({target:?}) 的域名未在 DOMAIN_POLICIES 中登记: {domain}"
                );
            }
        }

        assert!(off_campus_prefers_webvpn(RouteTarget::ConnectionRecovery));
        assert!(!is_direct_only_target(RouteTarget::ConnectionRecovery));
        assert!(is_direct_only_target(RouteTarget::Bhpan));
        assert!(is_direct_only_target(RouteTarget::HangzhouCgyy));
        assert!(is_direct_only_target(RouteTarget::Feature(
            ReadonlyFeature::Library
        )));
    }
}
