//! 同一上游域名的纯内存 `WebVPN` 软路由偏好（`TTL = 900s`，不写 `domain_routes.json`）。

use super::super::types::Operation;
use crate::routing::domains::RouteTarget;

#[must_use]
pub(in crate::facade) const fn operation_to_target(operation: Operation) -> RouteTarget {
    match operation {
        Operation::User => RouteTarget::User,
        Operation::CloudPrint => RouteTarget::CloudPrint,
        Operation::Bhpan => RouteTarget::Bhpan,
        Operation::HangzhouCgyy => RouteTarget::HangzhouCgyy,
        Operation::Authentication => RouteTarget::Authentication,
        Operation::ConnectionRecovery => RouteTarget::ConnectionRecovery,
        Operation::Feature(feature) => RouteTarget::Feature(feature),
    }
}

pub(in crate::facade) fn allowed(domain: &str) -> bool {
    crate::routing::domains::is_allowed_domain(domain)
}

pub(in crate::facade) fn domains(operation: Operation) -> &'static [&'static str] {
    crate::routing::domains::domains_for(operation_to_target(operation))
}

/// 兼容 `facade/routing` 调用的域名软路由视图；不保留磁盘文件，全内存 900 秒过期。
#[derive(Default)]
pub(in crate::facade) struct DomainRoutes {
    inner: crate::routing::domains::DomainRoutes,
    recovery: std::collections::BTreeMap<String, std::time::Instant>,
}

impl DomainRoutes {
    pub(in crate::facade) fn prefers_webvpn(&self, operation: Operation) -> bool {
        let now = std::time::Instant::now();
        domains(operation)
            .iter()
            .any(|domain| self.inner.prefers_webvpn_domain(domain, now))
    }

    pub(in crate::facade) fn require_webvpn(&mut self, domain: String) {
        if crate::routing::domains::is_direct_only_domain(&domain) || !allowed(&domain) {
            return;
        }
        let expires = std::time::Instant::now() + crate::routing::domains::DOMAIN_ROUTE_TTL;
        self.recovery.insert(domain, expires);
    }

    pub(in crate::facade) fn needs_webvpn(&self, operation: Operation) -> bool {
        let now = std::time::Instant::now();
        domains(operation)
            .iter()
            .any(|domain| self.recovery.get(*domain).is_some_and(|exp| *exp > now))
    }

    pub(in crate::facade) fn confirm_recovered(
        &mut self,
        reached: &std::collections::BTreeSet<String>,
        failed: Option<&str>,
    ) {
        let now = std::time::Instant::now();
        self.recovery.retain(|_, exp| *exp > now);
        let confirmed: Vec<_> = self
            .recovery
            .keys()
            .filter(|domain| reached.contains(*domain) && failed != Some(domain.as_str()))
            .cloned()
            .collect();
        for domain in confirmed {
            self.remember(&domain);
        }
    }

    pub(in crate::facade) fn remember(&mut self, domain: &str) {
        self.recovery.remove(domain);
        self.inner.remember(domain, std::time::Instant::now());
    }

    pub(in crate::facade) fn campus(&mut self) {
        self.recovery.clear();
        self.inner.clear();
    }

    pub(in crate::facade) fn forget(&mut self, domain: &str) {
        self.recovery.remove(domain);
        self.inner.forget(domain);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::ReadonlyFeature;
    #[test]
    fn 纯内存域名软路由表遵循直连例外且切回校园网立即清除() {
        let mut cache = DomainRoutes::default();
        cache.remember("spoc.buaa.edu.cn");
        for feature in [ReadonlyFeature::Spoc, ReadonlyFeature::Evaluation] {
            assert!(cache.prefers_webvpn(Operation::Feature(feature)));
        }
        assert!(!cache.prefers_webvpn(Operation::Feature(ReadonlyFeature::Judge)));
        cache.campus();
        assert!(!cache.prefers_webvpn(Operation::Feature(ReadonlyFeature::Spoc)));
    }

    #[test]
    fn 杭州场馆仅直连且恢复域名表遵守十五分钟有效期() {
        let mut cache = DomainRoutes::default();
        cache.require_webvpn("hzcgyy.buaa.edu.cn".into());
        cache.remember("cgyy.buaa.edu.cn");
        assert!(!cache.prefers_webvpn(Operation::HangzhouCgyy));
        assert!(!cache.needs_webvpn(Operation::HangzhouCgyy));
        assert!(cache.prefers_webvpn(Operation::Feature(ReadonlyFeature::Cgyy)));

        cache.require_webvpn("spoc.buaa.edu.cn".into());
        assert!(cache.needs_webvpn(Operation::Feature(ReadonlyFeature::Spoc)));
        cache.recovery.insert(
            "spoc.buaa.edu.cn".into(),
            std::time::Instant::now()
                .checked_sub(std::time::Duration::from_secs(1))
                .expect("valid past instant"),
        );
        assert!(!cache.needs_webvpn(Operation::Feature(ReadonlyFeature::Spoc)));
    }
}
