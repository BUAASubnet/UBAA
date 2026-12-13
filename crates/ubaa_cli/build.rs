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
    Ok(())
}
