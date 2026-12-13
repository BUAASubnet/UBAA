//! 只核对本轮证据和操作范围。卡片序号由宿主在本地解析，不接收模型提供的对象标识。
use super::{Field, Intent, Review, SchoolAction, SchoolPlan, personal_evidence};

pub(crate) fn numeral(c: char) -> bool {
    c.is_ascii_digit() || "零〇一二三四五六七八九十百两".contains(c)
}

/// 只核对原文与实参的边界，不把排除分句本身交给宿主做名称匹配。
pub(super) fn exclusion(raw: &str, value: &str, action: &str, op: SchoolAction) -> bool {
    if value.is_empty() || value.trim() != value {
        return false;
    }
    if let Some(rest) = raw
        .strip_prefix("除了")
        .or_else(|| raw.strip_prefix('除'))
        .or_else(|| raw.strip_prefix("排除"))
    {
        return rest.trim() == value || rest.strip_suffix('外').is_some_and(|v| v.trim() == value);
    }
    let Some(prefix) = raw.strip_suffix(value) else {
        return false;
    };
    let Some(verb) = prefix
        .trim_end()
        .strip_prefix("不要")
        .or_else(|| prefix.trim_end().strip_prefix(['别', '勿', '莫', '不']))
    else {
        return false;
    };
    !verb.is_empty() && (verb == action || op == SchoolAction::Evaluation && verb == "评")
}

fn ordinal(prompt: &str, term: &str) -> bool {
    term.contains(numeral)
        && prompt.match_indices(term).any(|(at, _)| {
            let tail = &prompt[at + term.len()..];
            !prompt[..at].ends_with(numeral) && !tail.starts_with(numeral)
        })
}

impl Review {
    /// 返回是否有本人明确委托全体办理的证据。无法完整核实则拒绝交付。
    pub(super) fn check_scope(
        &self,
        prompt: &str,
        plan: &SchoolPlan,
        proposed_all: Option<&str>,
    ) -> Option<bool> {
        let fields = self.fields.as_deref().unwrap_or_default();
        let count = |kind: Field| fields.iter().filter(|f| **f == kind).count();
        let card = count(Field::PreviousCard);
        let row = count(Field::PreviousRow) + count(Field::Previous);
        let names = count(Field::BatchName);
        let all = count(Field::BatchAll);
        // 首次提议和本轮隔离提取必须独立给出同一段全体量词，不能仅凭相同的操作类型扩权。
        let reviewed_all = fields
            .iter()
            .position(|f| *f == Field::BatchAll)
            .map(|i| plan.terms[i].as_str());
        if proposed_all != reviewed_all
            || plan
                .all_evidence
                .as_deref()
                .is_some_and(|s| Some(s) != reviewed_all)
        {
            return None;
        }
        let attachment = matches!(
            plan.operation,
            SchoolAction::SpocAttachmentDownload | SchoolAction::SpocSubmissionDownload
        );
        if fields.contains(&Field::Assignment) && !attachment {
            return None;
        }
        if card + row > 0 {
            let action = self.action.as_deref()?;
            // 只接受当轮肯定的动作证据。序号、指代或问题不能自己成为办理动作。
            if self.kind != Intent::Target
                || card > 1
                || row != 1
                || names + all > 0
                || fields.iter().zip(&plan.terms).any(|(field, term)| {
                    if matches!(field, Field::PreviousRow | Field::PreviousCard) {
                        return !personal_evidence(prompt, term) || !ordinal(prompt, term);
                    }
                    *field == Field::Previous
                        && (!personal_evidence(prompt, term)
                            || term.contains(numeral)
                            || action == term)
                })
            {
                return None;
            }
        }
        if names + all == 0 {
            return Some(false);
        }
        if !attachment
            && !matches!(
                plan.operation,
                SchoolAction::Evaluation
                    | SchoolAction::BhpanMove
                    | SchoolAction::BhpanCopy
                    | SchoolAction::BhpanDownload
                    | SchoolAction::BhpanDownloadReceived
            )
        {
            return None;
        }
        if names != 0 {
            let mut seen = std::collections::HashSet::new();
            return (names >= 2
                && all == 0
                && self.kind == Intent::Target
                && !fields.contains(&Field::Name)
                && fields
                    .iter()
                    .zip(&plan.terms)
                    .all(|(field, term)| *field != Field::BatchName || seen.insert(term)))
            .then_some(false);
        }
        let term = reviewed_all?;
        (all == 1
            && !term.contains(numeral)
            && self.kind == Intent::Delegate
            && !fields.contains(&Field::Name)
            && !self.action.as_deref()?.contains(term)
            && personal_evidence(prompt, term)
            && self.delegation.as_deref().is_some_and(|d| d.contains(term)))
        .then_some(true)
    }
}
