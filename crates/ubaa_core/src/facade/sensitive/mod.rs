//! 不进入普通读取DTO和缓存的短期显示能力。
mod lock_display;
pub use lock_display::CgyyLockDisplayLease;

#[must_use]
pub fn contains_credentials_or_local_path(text: &str) -> bool {
    static PRIVATE: std::sync::LazyLock<regex::Regex> = std::sync::LazyLock::new(|| {
        regex::Regex::new(concat!(
            r#"(?i)\b(?:(?:[a-z0-9]+[_-])*(?:password|pwd|api[ _-]?key|access[_-]?key|secret|token|cgyy_lock_code|student[_-]?id|school[_-]?id)|[a-z]*sess(?:ion)?id|authorization|cookie)["']?\s*[:=：]\s*["']?[^\s"']+"#,
            r"|\bbearer\s+\S+|\bsk-[a-z0-9_-]{16,}",
            r#"|(?:密码|验证码|学号|学生证号|提取码|门锁码|密钥)["']?\s*[：:=]\s*["']?[^\s"']+"#,
            r"|\bfile:///\S+",
            r#"|(?:^|[^A-Za-z0-9._/-])(?:/(?:users|home|private|tmp|var|volumes|etc|opt|root|mnt)/|~/|[a-z]:[\\/])[^\s"'`)\]]+"#,
        ))
        .expect("凭据与本地路径模式有效")
    });
    PRIVATE.is_match(text)
}
