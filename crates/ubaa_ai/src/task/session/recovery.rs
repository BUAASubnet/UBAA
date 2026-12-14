use super::{
    Event, Request, State, Step, Stop, TaskAccess, TaskError, TaskHost, TaskSession, TaskUsage,
    Ticket, WriteStatus,
};
use crate::{Assistant, task::Limits};

impl TaskSession {
    /// 已使用的请求和工具次数包含重认证前的调用。未报告的用量不当作零。
    #[must_use]
    pub fn usage(&self) -> TaskUsage {
        let current = self.host.usage();
        let prior = self.prior;
        if current.requests == 0 {
            return prior;
        }
        if prior.requests == 0 {
            return current;
        }
        TaskUsage {
            requests: prior.requests + current.requests,
            tools: prior.tools + current.tools,
            input_tokens: prior
                .input_tokens
                .zip(current.input_tokens)
                .and_then(|(a, b)| a.checked_add(b)),
            output_tokens: prior
                .output_tokens
                .zip(current.output_tokens)
                .and_then(|(a, b)| a.checked_add(b)),
        }
    }

    /// 仅供账号服务确认本任务主动发起的同号换代后，移交给新的本机句柄。
    /// 主动退出、切号及普通登录走 `cancel`，不能以账号同名恢复旧任务。
    #[must_use]
    pub fn handoff(&mut self, ticket: Ticket, assistant: &Assistant, access: TaskAccess) -> Event {
        if ticket != self.ticket || !matches!(self.state, State::Waiting(Request::Authenticate)) {
            return Event::Ignored;
        }
        if !self.frozen.same_profile(&access)
            || access.generation <= self.frozen.generation
            || assistant.check_account().is_err()
        {
            return self.stop(Stop::Denied);
        }
        let usage = self.usage();
        let remaining = Limits {
            requests: self.limits.requests.saturating_sub(usage.requests),
            tools: self.limits.tools.saturating_sub(usage.tools),
        };
        let checking = matches!(self.suspended, Some(Request::Action(Step::Check { .. })));
        if !checking {
            // 已核实的操作不能通过重新规划再做一遍。
            if self.host.model.has_effect()
                || self
                    .writes
                    .iter()
                    .any(|w| w.status != WriteStatus::NotExecuted)
            {
                return self.stop(Stop::Changed);
            }
            if remaining.requests == 0 || remaining.tools == 0 {
                return self.error(TaskError::Budget);
            }
        }
        let prior_messages = if checking {
            vec![]
        } else {
            self.host.model.prior_messages.clone()
        };
        let mut fresh = match TaskHost::with_prior_messages(
            assistant,
            &self.host.question,
            self.host.now,
            access.access,
            remaining,
            prior_messages,
        ) {
            Ok(host) => host,
            Err(error) => return self.error(error),
        };
        fresh.model.entry = self.host.model.entry;
        fresh.model.write_locked = self.write_locked;
        if self.host.tainted {
            fresh.taint();
        }
        self.prior = usage;
        self.once.clear();
        self.required.clear();
        self.frozen = access;
        if checking {
            // 原提交的策略只接收一次核对结果，不迁移模型消息、历史和新写权限。
            self.check_only = true;
            self.host.model = fresh.model;
            return self.restore();
        }
        self.suspended = None;
        self.host = fresh;
        self.writes.clear();
        self.state = State::Running;
        Event::Continue
    }
}
