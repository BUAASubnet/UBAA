use std::{env, fs, num::NonZeroU32, path::PathBuf};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    const POLICY: &str = "../../docs/site/tech/privacy-policy.md";
    println!("cargo::rerun-if-changed={POLICY}");

    // 与 GUI 共用隐私政策源文件，命令先于 GUI 启动时也要按新版本检查授权。
    let source = fs::read_to_string(POLICY)?;
    let mut lines = source.lines();
    if lines.next() != Some("---") {
        return Err("隐私政策缺少元数据".into());
    }
    let version = lines
        .take_while(|line| *line != "---")
        .find_map(|line| line.strip_prefix("policy_version:"))
        .ok_or("隐私政策缺少 policy_version")?
        .trim()
        .parse::<NonZeroU32>()?;
    let out = PathBuf::from(env::var_os("OUT_DIR").ok_or("缺少 OUT_DIR")?);
    fs::write(out.join("policy_version.rs"), version.to_string())?;
    if std::env::var("CARGO_CFG_TARGET_OS")? != "linux"
        || std::env::var("CARGO_CFG_TARGET_ENV")? == "ohos"
    {
        return Ok(());
    }
    println!("cargo::rerun-if-changed=native/service.cc");
    let secret = pkg_config::Config::new().probe("libsecret-1")?;
    // Rust 按 GType 名称使用此子类，静态链接时保留类型注册函数。
    cc::Build::new()
        .cpp(true)
        .std("c++17")
        .includes(secret.include_paths)
        .file("native/service.cc")
        .link_lib_modifier("+whole-archive")
        .try_compile("ubaa_vault_service")?;
    Ok(())
}
