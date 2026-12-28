//! Core 单向事件总线与生命周期事件定义。

use tokio::sync::broadcast;

use crate::domain::ConnectionMode;

const EVENT_CHANNEL_CAPACITY: usize = 128;

/// Core 向宿主推送的单向异步事件（禁止 Core 反向回调宿主闭环）。
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum CoreEvent {
    /// L0b 需要宿主从本地安全存储读取并回填密码（5 秒超时，超期转 `AuthNeedsInteraction`）。
    RequestL0bCredential {
        /// 本次凭据请求唯一标识。
        request_id: u64,
    },
    /// L0 自动认证冷却或需要宿主显式交互登录。
    AuthNeedsInteraction {
        /// 触发交互的原因（脱敏标识，不含凭据）。
        reason: String,
    },
    /// 后台自驱扫描器或写后静默刷新产生了新的缓存版本。
    ResourceUpdated {
        scope_key: Option<String>,
        /// 更新的资源范围键或名称。
        resource: String,
        /// 对应的 `control.mutation_seq` 版本号。
        mutation_seq: u64,
        /// 本批次扫描是否已完成。
        batch_final: bool,
    },
    /// 课表导入已读取的周次，最终落盘由扫描返回值确认。
    ScheduleImportProgress {
        term: String,
        completed_weeks: usize,
        total_weeks: usize,
    },
    /// 批量评教提交进度（仅包含完成计数、总数与当前课程展示名）。
    EvaluationSubmitProgress {
        completed: usize,
        total: usize,
        current_course: Option<String>,
    },
    /// 写入可能改变了业务状态，宿主需撤下旧操作并只读核对。
    ResourceNeedsRefresh {
        resource: String,
        /// 本机失效提交成功时携带新的水位。
        mutation_seq: Option<u64>,
    },
    /// 主会话认证或登出/冲突状态变更。
    SessionChanged {
        /// 发生变更的路线（`None` 表示全局会话变更）。
        route: Option<ConnectionMode>,
        /// 当前是否已持有有效认证会话。
        authenticated: bool,
    },
}

/// Core 单向广播事件总线，使用有界 `broadcast` 通道，不积压无界内存。
#[derive(Clone)]
pub(crate) struct CoreEventBus {
    sender: broadcast::Sender<CoreEvent>,
}

impl Default for CoreEventBus {
    fn default() -> Self {
        Self::new()
    }
}

impl CoreEventBus {
    #[must_use]
    pub(crate) fn new() -> Self {
        let (sender, _) = broadcast::channel(EVENT_CHANNEL_CAPACITY);
        Self { sender }
    }

    pub(crate) fn emit(&self, event: CoreEvent) {
        let _ = self.sender.send(event);
    }

    #[must_use]
    pub(crate) fn subscribe(&self) -> CoreEventReceiver {
        CoreEventReceiver {
            inner: self.sender.subscribe(),
        }
    }
}

/// Core 事件订阅接收端，封装有界广播通道供宿主与测试消费。
pub struct CoreEventReceiver {
    inner: broadcast::Receiver<CoreEvent>,
}

impl CoreEventReceiver {
    /// 接收事件并保留滞后状态，以便宿主重新同步仍挂起的认证请求。
    ///
    /// # Errors
    /// 接收端落后或通道关闭时返回对应的广播错误。
    pub async fn recv_result(&mut self) -> Result<CoreEvent, broadcast::error::RecvError> {
        self.inner.recv().await
    }

    /// 等待下一个事件；若慢消费者落后则跳过已淘汰消息并继续接收，通道关闭返回 `None`。
    pub async fn recv(&mut self) -> Option<CoreEvent> {
        loop {
            match self.inner.recv().await {
                Ok(event) => return Some(event),
                Err(broadcast::error::RecvError::Lagged(_)) => {}
                Err(broadcast::error::RecvError::Closed) => return None,
            }
        }
    }

    /// 非阻塞读取当前已到达队列中的事件。
    pub fn try_recv(&mut self) -> Option<CoreEvent> {
        loop {
            match self.inner.try_recv() {
                Ok(event) => return Some(event),
                Err(broadcast::error::TryRecvError::Lagged(_)) => {}
                Err(
                    broadcast::error::TryRecvError::Empty | broadcast::error::TryRecvError::Closed,
                ) => return None,
            }
        }
    }
}
