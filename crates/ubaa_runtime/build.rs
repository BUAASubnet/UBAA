fn main() -> Result<(), Box<dyn std::error::Error>> {
    if std::env::var_os("CARGO_FEATURE_DESKTOP").is_none()
        || std::env::var("CARGO_CFG_TARGET_OS")? != "linux"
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
