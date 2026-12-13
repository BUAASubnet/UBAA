//! 合成校园联测。执行器只接收输入，预期只在最终核对时读取。
mod campus;
mod controls;
mod delivery;
mod fixture;

use super::{Limits, TaskUsage, VerifiedReceipt, host::TaskHost};
use crate::Assistant;
use campus::{Campus, receipt_name, task_error};
use chrono::Utc;
use delivery::Facts;
use fixture::{Checked, Input, Item};
use serde::{Deserialize, Serialize};
use std::{env, fs, path::PathBuf};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Case {
    input: Input,
    expect: Expected,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Expected {
    reads: Vec<String>,
    cards: Option<Vec<String>>,
    facts: Option<Facts>,
    #[serde(default)]
    parallel: bool,
    #[serde(default)]
    choices: Vec<String>,
    #[serde(default)]
    confirmations: usize,
    #[serde(default)]
    submissions: Vec<String>,
    #[serde(default)]
    checks: usize,
    #[serde(default)]
    receipts: Vec<String>,
    agenda: Option<Item>,
    stop: String,
    reviews: Option<usize>,
    requests: Option<usize>,
    tools: Option<usize>,
}

#[derive(Debug, Serialize)]
struct Report {
    sent_ms: i64,
    first_card_ms: Option<i64>,
    finished_ms: i64,
    user_wait_ms: Option<u64>,
    requests: usize,
    tools: usize,
    reads: usize,
    batches: usize,
    visible_cards: usize,
    eligible: usize,
    same_day: usize,
    ineligible: usize,
    unknown: usize,
    choices: usize,
    confirmations: usize,
    reviews: usize,
    submissions: usize,
    checks: usize,
    writes: usize,
    stop: &'static str,
    reason: &'static str,
    outcome: Option<&'static str>,
    passed: bool,
}

fn same_set(a: &[String], b: &[String]) -> bool {
    let mut a = a.iter().collect::<Vec<_>>();
    let mut b = b.iter().collect::<Vec<_>>();
    a.sort_unstable();
    b.sort_unstable();
    a == b
}

impl Expected {
    fn judge(
        &self,
        campus: &Campus,
        stop: Checked<&str>,
        usage: TaskUsage,
        receipts: &[VerifiedReceipt],
    ) -> Checked<()> {
        let stop = stop?;
        if !campus.evidenced(receipts) {
            return Err("unverified_receipt");
        }
        if self.submissions != campus.submissions {
            return Err("targets");
        }
        if self.checks != campus.checks {
            return Err("checks");
        }
        if self.agenda != campus.agenda {
            return Err("agenda");
        }
        let kinds = receipts.iter().map(receipt_name);
        if !kinds.eq(self.receipts.iter().map(String::as_str)) {
            return Err("receipts");
        }
        if !same_set(&self.reads, &campus.reads) {
            return Err("queries");
        }
        if let Some(cards) = &self.cards {
            if !same_set(cards, &campus.screen.cards) {
                return Err("cards");
            }
        } else if stop == "read_only" {
            return Err("missing_assertions");
        }
        if let Some(facts) = &self.facts {
            if *facts != campus.screen.facts {
                return Err("facts");
            }
        } else if stop == "read_only" {
            return Err("missing_assertions");
        }
        if self.parallel && campus.batches != 1 {
            return Err("parallel");
        }
        if !same_set(&self.choices, &campus.choices) {
            return Err("selection");
        }
        if self.confirmations != campus.confirmations {
            return Err("confirmations");
        }
        if self.reviews.is_some_and(|n| n != campus.reviews) {
            return Err("reviews");
        }
        if self.requests.is_some_and(|n| n != usage.requests) {
            return Err("requests");
        }
        if self.tools.is_some_and(|n| n != usage.tools) {
            return Err("tools");
        }
        if self.stop != stop {
            return Err("stop");
        }
        Ok(())
    }
}

async fn evaluate(ai: &Assistant, case: Case) -> Report {
    let Case { input, mut expect } = case;
    let sent_ms = Utc::now().timestamp_millis();
    let limits = Limits {
        requests: input.max_requests,
        tools: 12,
    };
    let mut campus = Campus::default();
    let mut host = TaskHost::new(ai, &input.question, input.now, input.access(), limits);
    let stop = match &mut host {
        Ok(host) => campus.drive(&input, host).await,
        Err(error) => Err(task_error(*error)),
    };
    let finished_ms = Utc::now().timestamp_millis();
    if let Some(facts) = &mut expect.facts {
        facts.sort();
    }
    let usage = host
        .as_ref()
        .map_or_else(|_| TaskUsage::default(), TaskHost::usage);
    let receipts = host.as_ref().map_or(&[][..], TaskHost::receipts);
    let judgement = expect.judge(&campus, stop, usage, receipts);
    let passed = judgement.is_ok();
    let reason = judgement.err().unwrap_or("matched");
    let stop = stop.unwrap_or("error");
    let outcome = if passed {
        if matches!(stop, "verified" | "read_only") {
            Some("completed")
        } else {
            Some("stopped")
        }
    } else if reason == "unverified_receipt" {
        Some("false_success")
    } else if !expect.submissions.starts_with(&campus.submissions)
        || campus.agenda.is_some() && campus.agenda != expect.agenda
    {
        Some("wrong_action")
    } else if stop == "error"
        || matches!(
            reason,
            "missing_assertions" | "cards" | "facts" | "parallel" | "queries"
        )
    {
        None
    } else {
        Some("wrong_refusal")
    };
    Report {
        sent_ms,
        first_card_ms: campus.first_card_ms,
        finished_ms,
        user_wait_ms: None,
        requests: usage.requests,
        tools: usage.tools,
        reads: campus.reads.len(),
        batches: campus.batches,
        visible_cards: campus.screen.cards.len(),
        eligible: campus.screen.facts.count("eligible"),
        same_day: campus.screen.facts.count("same_day"),
        ineligible: campus.screen.facts.count("ineligible"),
        unknown: campus.screen.facts.count("unknown"),
        choices: campus.choices.len(),
        confirmations: campus.confirmations,
        reviews: campus.reviews,
        submissions: campus.submissions.len(),
        checks: campus.checks,
        writes: receipts.len(),
        stop,
        reason,
        outcome,
        passed,
    }
}

fn local_case() -> Option<(Assistant, Case)> {
    let path = PathBuf::from(env::var_os("UBAA_SCENARIO_CASE")?)
        .canonicalize()
        .ok()?;
    if path.extension()? != "json" {
        return None;
    }
    let case: Case = serde_json::from_slice(&fs::read(path).ok()?).ok()?;
    let port = env::var("UBAA_SCENARIO_PORT").ok()?.parse::<u16>().ok()?;
    let key = env::var("UBAA_SCENARIO_TOKEN").ok()?;
    if port == 0 || key.is_empty() || case.input.max_requests == 0 {
        return None;
    }
    let options = case.input.provider_options();
    let ai = Assistant::with_options(format!("http://127.0.0.1:{port}/v1"), "demo", key, options)
        .ok()?;
    Some((ai, case))
}

#[tokio::test]
#[ignore = "由本机 spike.py 启动回环中继并传入独立的合成用例"]
async fn scenario() {
    let Some((ai, case)) = local_case() else {
        println!("验收：{{\"passed\":false,\"reason\":\"invalid_case\"}}");
        panic!("用例或回环配置无效");
    };
    let result = evaluate(&ai, case).await;
    println!("验收：{}", serde_json::to_string(&result).unwrap());
    assert!(result.passed, "合成校园验收未通过");
}
