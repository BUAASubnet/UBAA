//! 模型只收到结构化投影。短引用到业务对象的映射和提交资格留在宿主与策略层。
use crate::{
    privacy,
    task::{Proposal, ReadQuery, ReadReply, Row, SchoolKind, TaskError, VerifiedReceipt},
};
use rig_core::tool::{ToolOutput, ToolResult};
use serde_json::json;
use std::collections::BTreeMap;

#[derive(Default)]
pub(super) struct Facts {
    targets: BTreeMap<String, SchoolKind>,
    verified: Vec<String>,
    reads: Vec<CachedRead>,
}

struct CachedRead {
    query: ReadQuery,
    result: ToolResult,
    reused: bool,
}

fn short(text: &str) -> Result<String, TaskError> {
    privacy::check(text)?;
    Ok(text.chars().take(64).collect())
}

fn reference(r: &str) -> bool {
    r.len() <= 16
        && r.as_bytes().first().is_some_and(u8::is_ascii_alphabetic)
        && r.bytes().all(|b| b.is_ascii_alphanumeric())
}

impl Facts {
    pub(super) fn invalidate(&mut self) {
        self.reads.clear();
        self.targets.clear();
    }
    pub(super) fn cached(&mut self, query: &ReadQuery) -> Result<Option<ToolResult>, TaskError> {
        let Some(read) = self.reads.iter_mut().find(|r| r.query == *query) else {
            return Ok(None);
        };
        if read.reused {
            return Err(TaskError::RepeatedCall);
        }
        read.reused = true;
        Ok(Some(read.result.clone()))
    }

    pub(super) fn permits_reference(&self, proposal: &Proposal) -> bool {
        match proposal {
            Proposal::School { action, target } => self.targets.get(target) == Some(action),
            Proposal::Agenda { source, .. } => {
                source.as_ref().is_none_or(|s| self.verified.contains(s))
            }
        }
    }

    /// 用临时集合验证整批回传，避免错误批次留下半批可用引用。
    pub(super) fn project(
        &mut self,
        query: &ReadQuery,
        reply: &ReadReply,
        reused: bool,
    ) -> Result<ToolResult, TaskError> {
        let mut rows = Vec::with_capacity(reply.rows.len());
        for row in &reply.rows {
            rows.push(match (query, row) {
                (ReadQuery::Calendar { .. }, Row::Calendar { name, date, start, end, not_arranged }) => {
                    json!({"name":short(name)?,"date":date,"start":start,"end":end,"not_arranged":not_arranged})
                }
                (ReadQuery::Loans, Row::Loan { reference:r, title, due_date, can_renew_times }) => {
                    self.register(r, SchoolKind::Renew)?;
                    json!({"ref":r,"title":short(title)?,"due_date":due_date,"can_renew_times":can_renew_times})
                }
                (ReadQuery::Venues { .. }, Row::Venue { reference:r, levels, start, end, available, restriction }) => {
                    self.register(r, SchoolKind::Reserve)?;
                    json!({"ref":r,"name":short(&levels.join(" · "))?,"start":start,"end":end,"available":available,"restriction":restriction.as_deref().map(short).transpose()?})
                }
                _ => return Err(TaskError::InvalidReply),
            });
        }
        let source = match query {
            ReadQuery::Calendar { kind, .. } => json!(kind),
            ReadQuery::Loans => json!("loans"),
            ReadQuery::Venues { .. } => json!("venues"),
        };
        let output = json!({"source":source,"status":reply.status,"rows":rows});
        let result = ToolResult::success(ToolOutput::text(output.to_string()));
        self.reads.push(CachedRead {
            query: query.clone(),
            result: result.clone(),
            reused,
        });
        Ok(result)
    }

    fn register(&mut self, r: &str, kind: SchoolKind) -> Result<(), TaskError> {
        if !reference(r) || self.targets.insert(r.into(), kind).is_some() {
            return Err(TaskError::InvalidReply);
        }
        Ok(())
    }

    pub(super) fn extend(&mut self, batch: Self) -> Result<(), TaskError> {
        if batch
            .targets
            .keys()
            .any(|r| self.targets.contains_key(r) || self.verified.contains(r))
        {
            return Err(TaskError::InvalidReply);
        }
        self.reads.extend(batch.reads);
        self.targets.extend(batch.targets);
        Ok(())
    }

    pub(super) fn confirm(
        &mut self,
        proposal: &Proposal,
        receipt: VerifiedReceipt,
    ) -> Result<ToolResult, TaskError> {
        let output = json!(receipt).to_string();
        match (proposal, receipt) {
            (
                Proposal::School {
                    action: SchoolKind::Renew,
                    target,
                },
                VerifiedReceipt::Renewed { reference, .. },
            ) if target == &reference => self.verified.push(reference),
            (
                Proposal::School {
                    action: SchoolKind::Reserve,
                    target,
                },
                VerifiedReceipt::Reserved {
                    reference,
                    start,
                    end,
                },
            ) if target == &reference && end > start => self.verified.push(reference),
            (Proposal::Agenda { kind, .. }, VerifiedReceipt::Created { kind: created })
                if *kind == created => {}
            _ => return Err(TaskError::InvalidReply),
        }
        // 办理后的实际占用、资格等可能已变；新查询应重新读取，旧候选不能再次交付。
        self.invalidate();
        Ok(ToolResult::success(ToolOutput::text(output)))
    }
}
