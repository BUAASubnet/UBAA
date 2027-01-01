use crate::{
    ops::{OpError, OpSpec},
    output::Destination,
    terminal::Echo,
};
use clap::ArgMatches;
use serde_json::{Map, Value};
use std::{
    io::{BufRead, BufReader, Read},
    path::{Path, PathBuf},
};
use zeroize::Zeroizing;

type Result<T> = std::result::Result<T, OpError>;
const LIMIT: u64 = 1_048_576;
pub(crate) type Reader = Box<dyn BufRead + Send>;

async fn read(mut input: Reader, line: bool, limit: u64) -> Result<(Reader, Zeroizing<Vec<u8>>)> {
    tokio::task::spawn_blocking(move || {
        let mut bytes = Zeroizing::new(Vec::new());
        let mut part = (&mut input).take(limit + 1);
        let n = if line {
            part.read_until(b'\n', &mut bytes)
        } else {
            part.read_to_end(&mut bytes)
        }
        .map_err(|_| OpError::internal("无法读取命令输入"))?;
        if n as u64 > limit {
            return Err(OpError::invalid("命令输入过大"));
        }
        Ok((input, bytes))
    })
    .await
    .map_err(|_| OpError::internal("无法读取命令输入"))?
}

async fn line(
    input: Reader,
    prompt: &str,
    secret: bool,
    limit: u64,
    stderr: &Destination,
) -> Result<(Reader, Zeroizing<Vec<u8>>)> {
    // 回显守卫留在可取消的任务中，阻塞读取即使尚未返回也能恢复终端。
    let echo = if secret {
        Some(Echo::hide().map_err(|_| OpError::internal("无法关闭终端回显"))?)
    } else {
        None
    };
    if !prompt.is_empty() {
        stderr
            .message(prompt.to_owned())
            .await
            .map_err(|()| OpError::internal("无法写入提示"))?;
    }
    let result = read(input, true, limit).await;
    if let Some(echo) = echo {
        echo.restore()
            .map_err(|_| OpError::internal("无法恢复终端回显"))?;
        stderr
            .message("\n".into())
            .await
            .map_err(|()| OpError::internal("无法写入提示"))?;
    }
    result
}

fn object(bytes: &[u8]) -> Result<Map<String, Value>> {
    serde_json::from_slice(bytes).map_err(|_| OpError::invalid("输入必须是有效的 JSON 对象"))
}

fn field_value(values: clap::parser::Values<Value>) -> Value {
    let mut values = values;
    let mut first = values.next().unwrap_or_default();
    if let Value::Array(items) = &mut first {
        for value in values {
            if let Value::Array(rest) = value {
                items.extend(rest);
            }
        }
    }
    first
}

fn text(bytes: &[u8]) -> Result<Value> {
    let s = std::str::from_utf8(bytes).map_err(|_| OpError::invalid("输入必须为 UTF-8"))?;
    Ok(Value::String(s.trim_end_matches(['\r', '\n']).to_owned()))
}

async fn login_options(
    data: &Map<String, Value>,
    piped: bool,
    terminal: bool,
    stderr: &Destination,
) -> Result<bool> {
    let saved = data.get("use_saved") == Some(&Value::Bool(true));
    if saved && (piped || data.contains_key("username") || data.contains_key("password")) {
        return Err(OpError::invalid("--use-saved 不能与账号或密码同时使用"));
    }
    if terminal && data.get("remember_password") == Some(&Value::Bool(true)) {
        stderr
            .message(
                "记住密码后，同一配置的 CLI 和 MCP 均可自动登录此账号，退出或切号时清除。\n".into(),
            )
            .await
            .map_err(|()| OpError::internal("无法写入提示"))?;
    }
    Ok(saved)
}

async fn passphrase(
    input: Reader,
    terminal: bool,
    stderr: &Destination,
) -> Result<(Reader, Zeroizing<String>)> {
    let (input, bytes) = line(input, "", terminal, LIMIT, stderr).await?;
    let phrase = std::str::from_utf8(&bytes)
        .map_err(|_| OpError::invalid("同步口令必须为 UTF-8"))?
        .trim_end_matches(['\r', '\n']);
    if phrase.is_empty() {
        return Err(OpError::invalid("未读取到同步口令"));
    }
    Ok((input, Zeroizing::new(phrase.to_owned())))
}

pub(super) async fn prepare(
    spec: &OpSpec,
    mut args: ArgMatches,
    mut input: Reader,
    terminal: bool,
    stderr: &Destination,
) -> Result<(Value, Reader, Option<Zeroizing<String>>)> {
    let schema = (spec.input_schema)();
    let Some(props) = schema["properties"].as_object().filter(|p| !p.is_empty()) else {
        return Ok((serde_json::json!({}), input, None));
    };
    if props.contains_key("passphrase_stdin") {
        if !args.get_flag("passphrase_stdin") {
            return Err(OpError::invalid("请使用 --passphrase-stdin"));
        }
        let mut data = serde_json::json!({"passphrase_stdin": true});
        if props.contains_key("vault_id")
            && let Some(id) = args.remove_one::<Value>("vault_id")
        {
            data["vault_id"] = id;
        }
        let (reader, phrase) = passphrase(input, terminal, stderr).await?;
        return Ok((data, reader, Some(phrase)));
    }
    let login = spec.id == "auth.login";
    let username_stdin = login && args.get_flag("username-stdin");
    let password = props.contains_key("password");
    let password_stdin = password && args.get_flag("password-stdin");
    let mut data = if let Some(path) = args.remove_one::<PathBuf>("input") {
        let bytes;
        if path == Path::new("-") {
            if username_stdin || password_stdin {
                return Err(OpError::invalid(
                    "--input - 不能与单独读取用户名或密码的选项共用标准输入",
                ));
            }
            let _echo = if terminal && password {
                Some(Echo::hide().map_err(|_| OpError::internal("无法关闭终端回显"))?)
            } else {
                None
            };
            (input, bytes) = read(input, false, LIMIT).await?;
        } else {
            let file = tokio::task::spawn_blocking(move || std::fs::File::open(path))
                .await
                .map_err(|_| OpError::internal("无法打开输入文件"))?
                .map_err(|_| OpError::invalid("无法打开输入文件"))?;
            (_, bytes) = read(Box::new(BufReader::new(file)), false, LIMIT).await?;
        }
        object(&bytes)?
    } else if let Some(json) = args.remove_one::<String>("input-json") {
        object(json.as_bytes())?
    } else {
        Map::new()
    };
    for key in props.keys() {
        if let Ok(Some(value)) = args.try_remove_one::<Value>(&format!("positional_{key}")) {
            data.insert(key.clone(), value);
        }
        if let Some(values) = args.remove_many::<Value>(key) {
            data.insert(key.clone(), field_value(values));
        }
    }
    let saved =
        login && login_options(&data, username_stdin || password_stdin, terminal, stderr).await?;
    if username_stdin
        || (login && !saved && terminal && !data.contains_key("username") && !password_stdin)
    {
        let prompt = if username_stdin { "" } else { "用户名：" };
        let bytes;
        (input, bytes) = line(input, prompt, false, LIMIT, stderr).await?;
        data.insert("username".into(), text(&bytes)?);
    }
    let required_password = schema["required"]
        .as_array()
        .is_some_and(|fields| fields.iter().any(|v| v == "password"));
    if password_stdin
        || ((required_password || (login && !saved)) && terminal && !data.contains_key("password"))
    {
        let prompt = if password_stdin { "" } else { "密码：" };
        let bytes;
        (input, bytes) = line(input, prompt, terminal, LIMIT, stderr).await?;
        let value = text(&bytes)?;
        if value == "" && password_stdin {
            return Err(OpError::invalid("未读取到密码"));
        }
        if value != "" {
            data.insert("password".into(), value);
        }
    }
    validate_required(spec.id, &schema, &data, saved)?;
    Ok((Value::Object(data), input, None))
}

fn validate_required(
    id: &str,
    schema: &Value,
    data: &Map<String, Value>,
    saved: bool,
) -> Result<()> {
    if id == "auth.login"
        && !saved
        && ["username", "password"].iter().any(|key| {
            data.get(*key)
                .and_then(Value::as_str)
                .is_none_or(str::is_empty)
        })
    {
        return Err(OpError::invalid("请输入用户名和密码，或使用 --use-saved"));
    }
    if let Some(required) = schema["required"].as_array() {
        for key in required.iter().filter_map(Value::as_str) {
            if data
                .get(key)
                .is_none_or(|v| v.is_null() && !(id == "sync.pref.set" && key == "value"))
            {
                return Err(OpError::invalid(&format!(
                    "缺少必填参数 --{}",
                    key.replace('_', "-")
                )));
            }
        }
    }
    Ok(())
}

pub(crate) fn validate_frame(frame: &ubaa_core::facade::CaptchaFrame) -> Result<()> {
    let pixels = u64::from(frame.width) * u64::from(frame.height);
    if pixels == 0 || pixels.checked_mul(4) != Some(frame.rgba.len() as u64) {
        return Err(OpError::internal("验证码尺寸错误"));
    }
    Ok(())
}

pub(crate) fn captcha_png(frame: &ubaa_core::facade::CaptchaFrame) -> Result<Vec<u8>> {
    use image::{ExtendedColorType, ImageEncoder, codecs::png::PngEncoder};
    validate_frame(frame)?;
    let mut bytes = Vec::new();
    PngEncoder::new(&mut bytes)
        .write_image(
            &frame.rgba,
            frame.width,
            frame.height,
            ExtendedColorType::Rgba8,
        )
        .map_err(|_| OpError::internal("无法生成验证码图片"))?;
    Ok(bytes)
}

pub(crate) struct LoginPrompt {
    pub reader: Reader,
    pub stderr: Destination,
}

struct CaptchaFile(PathBuf);
impl Drop for CaptchaFile {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

impl LoginPrompt {
    pub async fn confirm_submit(self) -> Result<Self> {
        let question = "已无需验证码，继续提交登录？[y/N] ";
        let (reader, answer) = line(self.reader, question, false, 16, &self.stderr).await?;
        if !answer.trim_ascii().eq_ignore_ascii_case(b"y") {
            return Err(crate::command::StopReason::Cancelled.into());
        }
        Ok(Self {
            reader,
            stderr: self.stderr,
        })
    }

    pub async fn answer(
        self,
        route: ubaa_core::facade::ConnectionMode,
        frame: &ubaa_core::facade::CaptchaFrame,
    ) -> Result<(Self, Option<ubaa_core::facade::SecretValue>)> {
        use std::io::Write;
        let path = std::env::temp_dir().join(format!("ubaa-{}.png", uuid::Uuid::new_v4()));
        let mut options = std::fs::OpenOptions::new();
        options.create_new(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options
            .open(&path)
            .map_err(|_| OpError::internal("无法创建验证码文件"))?;
        let image = CaptchaFile(path);
        file.write_all(&captcha_png(frame)?)
            .map_err(|_| OpError::internal("无法保存验证码"))?;
        drop(file);
        let prompt = format!(
            "请打开本机图片 {}\n输入 {route:?} 验证码（输入 :refresh 刷新）：",
            image.0.display()
        );
        let (reader, bytes) = line(self.reader, &prompt, false, 1024, &self.stderr).await?;
        let answer = std::str::from_utf8(&bytes)
            .map_err(|_| OpError::invalid("验证码必须为 UTF-8"))?
            .trim();
        if answer.is_empty() {
            return Err(OpError::invalid("未输入验证码"));
        }
        Ok((
            Self {
                reader,
                stderr: self.stderr,
            },
            (answer != ":refresh").then(|| ubaa_core::facade::SecretValue::new(answer)),
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::io::Cursor;

    async fn parse(id: &str, flags: &[&str], stdin: &'static [u8]) -> Value {
        parse_with_terminal(id, flags, stdin, false).await
    }
    async fn parse_with_terminal(
        id: &str,
        flags: &[&str],
        stdin: &'static [u8],
        terminal: bool,
    ) -> Value {
        let spec = crate::ops::find_by_id(id).unwrap();
        let argv = std::iter::once("ubaa-cli")
            .chain(spec.cli_path.iter().copied())
            .chain(flags.iter().copied());
        let mut matches = crate::command::cli().try_get_matches_from(argv).unwrap();
        while let Some((_, sub)) = matches.remove_subcommand() {
            matches = sub;
        }
        prepare(
            spec,
            matches,
            Box::new(Cursor::new(stdin)),
            terminal,
            &Destination::new(std::io::sink()),
        )
        .await
        .unwrap()
        .0
    }

    #[tokio::test]
    async fn 单项覆盖保留字段类型和未传入的默认值() {
        let data = parse(
            "agenda.overlay.set",
            &[
                "--input-json",
                r#"{"source":"course","upstream_id":"1","hidden":true}"#,
                "--hidden=false",
                "--completion",
                "inherit",
            ],
            b"",
        )
        .await;
        assert_eq!(
            data,
            json!({"source":"course","upstream_id":"1","hidden":false,"completion":"inherit"})
        );
        let data = parse(
            "bykc.sign_in",
            &["--input", "-", "--course-id", "4", "--lat", "-1.25"],
            br#"{"course_id":1,"lng":2.0}"#,
        )
        .await;
        assert_eq!(data, json!({"course_id":4,"lat":-1.25,"lng":2.0}));
        let data = parse(
            "bhpan.download",
            &[
                "--paths",
                "a",
                "--paths",
                r#"["b","c"]"#,
                "--output-path",
                "dir",
                "--overwrite",
            ],
            b"",
        )
        .await;
        assert_eq!(
            data,
            json!({"paths":["a","b","c"],"output_path":"dir","overwrite":true})
        );
    }

    #[tokio::test]
    async fn 可选分享密码在终端不提示() {
        let input = parse_with_terminal(
            "bhpan.upload",
            &["--parent", "/", "--file", "test", "--name", "test"],
            b"",
            true,
        )
        .await;
        assert!(input.get("password").is_none());
    }

    #[tokio::test]
    async fn 方括号开头的照片路径按字面读取() {
        let input = parse("repair.create",&["--input-json",r#"{"kind":"repair","campus_id":"a","community_id":"b","building_id":"c","room":"d","phone":"e","content":"f"}"#,"--photo-paths","[现场]漏水.jpg"], b"").await;
        assert_eq!(input["photo_paths"], json!(["[现场]漏水.jpg"]));
    }

    #[tokio::test]
    async fn 使用已保存凭据不读取终端账号和密码() {
        let input = parse_with_terminal("auth.login", &["--use-saved"], b"", true).await;
        assert_eq!(input, json!({"use_saved": true}));
    }

    #[tokio::test]
    async fn 用户名和密码分行读取() {
        let login = parse(
            "auth.login",
            &["--username-stdin", "--password-stdin"],
            b"fixture\r\nsynthetic-only\r\n",
        )
        .await;
        assert_eq!(login["username"], "fixture");
        assert_eq!(login["password"], "synthetic-only");
    }
}
