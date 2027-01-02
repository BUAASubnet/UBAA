//! 后台任务和前台使用同一 BridgeRuntime。授权包只通过字节数组传递。
use crate::bg_ffi;
use jni::{
    Env, EnvUnowned, Outcome,
    objects::{JByteArray, JObject, JString},
    refs::Reference,
    sys::{jboolean, jlong},
};
use std::panic::{AssertUnwindSafe, catch_unwind};
use ubaa_core::{account::AccountId, notifications};
use zeroize::Zeroizing;

fn grant_bytes(env: &Env<'_>, grant: &JByteArray<'_>) -> Option<Zeroizing<Vec<u8>>> {
    if grant.len(env).ok()? > ubaa_core::notifications::MAX_GRANT_BYTES {
        return None;
    }
    env.convert_byte_array(grant).ok().map(Zeroizing::new)
}

fn optional_digest(env: &Env<'_>, digest: &JString<'_>) -> Option<String> {
    if digest.is_null() {
        Some(String::new())
    } else {
        digest.try_to_string(env).ok()
    }
}

// 任何 JNI 转换错误和 panic 都不携带输入或异常正文返回宿主。
fn scrubbed<'a, T: Default>(
    mut env: EnvUnowned<'a>,
    fallback: impl FnOnce(&mut Env<'a>) -> T,
    work: impl FnOnce(&mut Env<'a>) -> Option<T>,
) -> T {
    let result = env.with_env(|env| {
        Ok::<_, jni::errors::Error>(
            catch_unwind(AssertUnwindSafe(|| work(env)))
                .ok()
                .flatten()
                .unwrap_or_else(|| fallback(env)),
        )
    });
    match result.into_outcome() {
        Outcome::Ok(value) => value,
        _ => T::default(),
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_cn_edu_ubaa_ubaa_1flutter_BridgeRuntime_runBackgroundPoll<'a>(
    env: EnvUnowned<'a>,
    _this: JObject<'a>,
    config: JString<'a>,
    grant: JByteArray<'a>,
    expected_grant_sha256_hex: JString<'a>,
    now: jlong,
    budget: jlong,
    allow_ocr: jboolean,
) -> JString<'a> {
    scrubbed(
        env,
        |env| env.new_string(bg_ffi::ERROR).unwrap_or_default(),
        |env| {
            let dir = config.try_to_string(env).ok()?;
            let bytes = grant_bytes(env, &grant)?;
            if expected_grant_sha256_hex.is_null() {
                return None;
            }
            let digest = expected_grant_sha256_hex.try_to_string(env).ok()?;
            let json = bg_ffi::run(
                &dir,
                &bytes,
                &digest,
                now,
                u64::try_from(budget).ok()?,
                allow_ocr,
            )?;
            env.new_string(json).ok()
        },
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_cn_edu_ubaa_ubaa_1flutter_BridgeRuntime_ackBackgroundDeliveries<'a>(
    env: EnvUnowned<'a>,
    _this: JObject<'a>,
    config: JString<'a>,
    grant: JByteArray<'a>,
    expected_grant_sha256_hex: JString<'a>,
    ids: JString<'a>,
) -> jboolean {
    scrubbed(
        env,
        |_| false,
        |env| {
            let dir = config.try_to_string(env).ok()?;
            let bytes = grant_bytes(env, &grant)?;
            let digest = optional_digest(env, &expected_grant_sha256_hex)?;
            Some(bg_ffi::ack(
                &dir,
                &bytes,
                &digest,
                &ids.try_to_string(env).ok()?,
            ))
        },
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_cn_edu_ubaa_ubaa_1flutter_BridgeRuntime_revokeBackgroundAccount<'a>(
    env: EnvUnowned<'a>,
    _this: JObject<'a>,
    config: JString<'a>,
    account: JString<'a>,
) -> jboolean {
    scrubbed(
        env,
        |_| false,
        |env| {
            Some(bg_ffi::revoke(
                &config.try_to_string(env).ok()?,
                &account.try_to_string(env).ok()?,
            ))
        },
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_cn_edu_ubaa_ubaa_1flutter_BridgeRuntime_nativeWriteSealedGrant<'a>(
    env: EnvUnowned<'a>,
    _this: JObject<'a>,
    config: JString<'a>,
    account: JString<'a>,
    sealed: JByteArray<'a>,
) -> jboolean {
    scrubbed(
        env,
        |_| false,
        |env| {
            let dir = config.try_to_string(env).ok()?;
            let id = AccountId::parse(&account.try_to_string(env).ok()?).ok()?;
            let bytes = grant_bytes(env, &sealed)?;
            Some(notifications::write_sealed_grant(dir.as_ref(), &id, &bytes).is_ok())
        },
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_cn_edu_ubaa_ubaa_1flutter_BridgeRuntime_nativeReadSealedGrant<'a>(
    env: EnvUnowned<'a>,
    _this: JObject<'a>,
    config: JString<'a>,
    account: JString<'a>,
) -> JByteArray<'a> {
    scrubbed(
        env,
        |_| JByteArray::default(),
        |env| {
            let dir = config.try_to_string(env).ok()?;
            let id = AccountId::parse(&account.try_to_string(env).ok()?).ok()?;
            let bytes = notifications::read_sealed_grant(dir.as_ref(), &id).ok()??;
            env.byte_array_from_slice(&bytes).ok()
        },
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_cn_edu_ubaa_ubaa_1flutter_BridgeRuntime_nativeDeleteSealedGrant<'a>(
    env: EnvUnowned<'a>,
    _this: JObject<'a>,
    config: JString<'a>,
    account: JString<'a>,
) -> jboolean {
    scrubbed(
        env,
        |_| false,
        |env| {
            let dir = config.try_to_string(env).ok()?;
            let id = AccountId::parse(&account.try_to_string(env).ok()?).ok()?;
            Some(notifications::delete_sealed_grant(dir.as_ref(), &id).is_ok())
        },
    )
}
