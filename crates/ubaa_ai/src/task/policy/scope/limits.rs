//! 对模型的自动上限再收窄。只消去本机已经核实的参数，剩余限定交给用户决定。
use super::{SchoolKind, Stop, clauses, negated, personal_time, time};

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(in crate::task::policy) struct Filters {
    pub(in crate::task::policy) minimum_renewals: u32,
    pub(super) needs_confirmation: bool,
    only: Option<String>,
    exclude: Vec<String>,
    unquoted: Vec<String>,
}

impl Filters {
    pub fn bind(
        text: &str,
        names: &[String],
        school: Option<SchoolKind>,
        dependent: bool,
    ) -> Result<Self, Stop> {
        let mut result = Self {
            minimum_renewals: 1,
            ..Self::default()
        };
        let mut quoted = names.iter();
        for clause in clauses(text) {
            let lower = renewal_bound(clause).transpose()?;
            if let Some(minimum) = lower {
                result.minimum_renewals = result.minimum_renewals.max(minimum);
            }
            if let Some(kind) = school {
                result.needs_confirmation |= !bound(clause, kind, dependent, lower);
            }
            // 对其余对象不操作，不能解释成对某个具体对象的排除。
            let negative = negated(clause)
                && !clause.starts_with("其他")
                && (school.is_some() || clause.contains('□'));
            let exclusion = negative || clause.contains('除');
            if exclusion && !clause.contains('□') {
                let value = excluded_value(clause).ok_or(Stop::Incomplete)?;
                result.unquoted.push(value.to_owned());
                continue;
            }
            for (i, _) in clause.match_indices('□') {
                let name = quoted
                    .next()
                    .filter(|s| !s.is_empty())
                    .ok_or(Stop::Incomplete)?;
                let prefix = clause[..i].trim_end();
                let tail = clause[i + '□'.len_utf8()..].trim();
                if negated(prefix)
                    || prefix.trim_end_matches('了').ends_with('除')
                    || tail.starts_with('外')
                {
                    if !tail.is_empty() && tail != "外" {
                        return Err(Stop::Incomplete);
                    }
                    result.exclude.push(name.clone());
                } else if exclusion {
                    return Err(Stop::Incomplete);
                } else if result.only.replace(name.clone()).is_some() {
                    return Err(Stop::Unsupported);
                }
            }
        }
        Ok(result)
    }

    pub(in crate::task::policy) fn resolve<'a>(
        &self,
        names: &(impl Iterator<Item = &'a str> + Clone),
    ) -> Result<(), Stop> {
        if self
            .unquoted
            .iter()
            .any(|excluded| !names.clone().any(|name| name == excluded))
        {
            return Err(Stop::Incomplete);
        }
        Ok(())
    }

    pub(in crate::task::policy) fn matches(&self, name: &str) -> Result<bool, Stop> {
        if name.trim().is_empty() && (self.only.is_some() || !self.exclude.is_empty()) {
            return Err(Stop::Incomplete);
        }
        Ok(self.only.as_ref().is_none_or(|s| s == name)
            && !self.exclude.iter().chain(&self.unquoted).any(|s| s == name))
    }
}

fn excluded_value(clause: &str) -> Option<&str> {
    let value = clause
        .strip_prefix("排除")
        .or_else(|| clause.strip_prefix("除了"))
        .or_else(|| clause.strip_prefix('除')?.strip_suffix('外'))?
        .trim();
    (!value.is_empty()).then_some(value)
}

/// 只接收可复算的下界。未支持的关系或数值不能当作“只要还有次数”。
fn renewal_bound(clause: &str) -> Option<Result<u32, Stop>> {
    let (prefix, tail) = clause.split_once("续借次数")?;
    let expr = tail.trim().trim_end_matches("的书").trim();
    if expr.is_empty()
        && !prefix
            .trim_end_matches('次')
            .trim_end()
            .ends_with(crate::business::review::numeral)
    {
        return Some(Ok(1));
    }
    let value = expr
        .strip_prefix("至少")
        .or_else(|| expr.strip_prefix(">="))
        .and_then(|s| {
            s.trim()
                .trim_start_matches('为')
                .trim_end_matches('次')
                .trim()
                .parse()
                .ok()
        });
    Some(value.ok_or(Stop::Unsupported))
}

// 未识别的前置、后置和独立分句一律不能免确认。动作之外的日期条件也必须绑定到实际比较。
fn bound(clause: &str, kind: SchoolKind, dependent: bool, minimum: Option<u32>) -> bool {
    if dependent && (clause == "再" || clause.trim_end_matches('再').ends_with('后')) {
        return true;
    }
    // 明确排除由 Filters::bind 核实。没有对应对象时该步骤会直接停止。
    if clause.contains('除') || negated(clause) {
        return true;
    }
    match kind {
        SchoolKind::Renew => {
            if !clause.contains("帮我")
                && (minimum.is_some()
                    || clause.contains("考试前") && clause.contains("到期")
                    || clause.ends_with("让我选"))
            {
                return true;
            }
            let Some((prefix, object)) = clause.split_once("续借") else {
                return false;
            };
            let prefix = prefix.trim_end_matches("帮我").trim_start_matches('请');
            (prefix.is_empty()
                || prefix
                    .strip_suffix("一本就")
                    .is_some_and(|p| matches!(p, "" | "正好" | "只有")))
                && matches!(object.trim(), "" | "□" | "一本")
        }
        SchoolKind::Reserve => {
            let Some((prefix, object)) = clause.split_once('约') else {
                return time::bound_period(clause).is_empty();
            };
            let prefix = prefix
                .trim_end_matches('预')
                .trim_end_matches("帮我")
                .trim_start_matches('请');
            let rest = time::bound_period(prefix)
                .trim_start_matches('在')
                .trim_start_matches('我')
                .trim_end_matches(['的', '时', '候']);
            (rest.is_empty() || personal_time(rest) == Some(rest))
                && matches!(
                    object.trim().trim_start_matches("一间"),
                    "□" | "研讨室" | "场地"
                )
        }
    }
}
