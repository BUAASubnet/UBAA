use super::{Context, Domain, Empty, OpError, OpSuccess, Output, Session, SyncStore, now, online};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Serialize, JsonSchema)]
pub(super) struct Identity {
    vault_id: String,
    key_id: String,
    version: u64,
}
impl From<(Uuid, Uuid, u64)> for Identity {
    fn from((v, k, version): (Uuid, Uuid, u64)) -> Self {
        Self {
            vault_id: v.to_string(),
            key_id: k.to_string(),
            version,
        }
    }
}
#[derive(Serialize, JsonSchema)]
pub(super) struct State {
    vault_unlocked: bool,
    vault_identity: Option<Identity>,
}
pub(super) async fn state(session: &Session, store: &SyncStore) -> Result<State, OpError> {
    Ok(State {
        vault_unlocked: session.rvk().await?.is_some(),
        vault_identity: store.try_vault_identity()?.map(Into::into),
    })
}

#[derive(Serialize, JsonSchema)]
pub(super) struct Detection {
    has_agenda: bool,
    has_preferences: bool,
    has_encrypted_vault: bool,
    available_domains: Vec<&'static str>,
    vaults: Vec<Identity>,
}
pub(super) async fn detect(ctx: Context, _: Empty) -> Output<Detection> {
    let bound = online(&ctx).await?;
    let p = Box::pin(bound.client.detect_cloud_sync_presence()).await?;
    let heads = Box::pin(bound.client.discover_sync_vaults()).await?;
    Ok(OpSuccess::new(Detection {
        has_agenda: p.has_agenda,
        has_preferences: p.has_preferences,
        has_encrypted_vault: p.has_encrypted_vault,
        available_domains: p.available_domains.into_iter().map(Domain::slug).collect(),
        vaults: heads
            .vaults
            .into_iter()
            .map(|h| (h.vault_id, h.key_id, h.version).into())
            .collect(),
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Passphrase {
    /// 必须从标准输入读取一行口令。
    passphrase_stdin: bool,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Unlock {
    #[serde(flatten)]
    input: Passphrase,
    #[schemars(with = "Option<String>")]
    vault_id: Option<Uuid>,
}
enum Action {
    Init,
    Reset,
    Unlock(Option<Uuid>),
    Change,
}
async fn apply(ctx: Context, input: Passphrase, action: Action) -> Output<State> {
    let phrase = ctx
        .passphrase
        .as_deref()
        .filter(|_| input.passphrase_stdin)
        .ok_or_else(|| OpError::invalid("请使用 --passphrase-stdin"))?;
    let session = ctx.session().await?;
    let store = session.sync_store()?;
    let bound = online(&ctx).await?;
    let client = &bound.client;
    let rvk = match action {
        Action::Init => Box::pin(client.init_sync_vault(&store, phrase, now())).await?,
        Action::Reset => Box::pin(client.reset_sync_vault(&store, phrase, now())).await?,
        Action::Unlock(id) => Box::pin(client.unlock_sync_vault(&store, phrase, id)).await?,
        Action::Change => {
            let key = session.rvk().await?.ok_or_else(locked)?;
            Box::pin(client.change_sync_passphrase(&store, &key, phrase)).await?;
            return Ok(OpSuccess::new(state(&session, &store).await?));
        }
    };
    session.save_rvk(Some(&rvk)).await?;
    Ok(OpSuccess::new(state(&session, &store).await?))
}
pub(super) fn locked() -> OpError {
    OpError::invalid("同步保险库已锁定，请先执行 sync unlock")
}
pub(super) async fn init(ctx: Context, input: Passphrase) -> Output<State> {
    apply(ctx, input, Action::Init).await
}
pub(super) async fn reset(ctx: Context, input: Passphrase) -> Output<State> {
    apply(ctx, input, Action::Reset).await
}
pub(super) async fn unlock(ctx: Context, input: Unlock) -> Output<State> {
    apply(ctx, input.input, Action::Unlock(input.vault_id)).await
}
pub(super) async fn change(ctx: Context, input: Passphrase) -> Output<State> {
    apply(ctx, input, Action::Change).await
}
pub(super) async fn lock(ctx: Context, _: Empty) -> Output<State> {
    let session = ctx.session().await?;
    session.save_rvk(None).await?;
    Ok(OpSuccess::new(
        state(&session, &session.sync_store()?).await?,
    ))
}
