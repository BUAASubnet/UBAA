use crate::command::{
    CommandControl, OutputReader, OutputWriter, bounded_output, io::schema::CliJsonEnvelope,
};
use serde_json::Value;
use std::{
    io::{self, Write},
    sync::{Arc, Mutex},
    time::Duration,
};
use ubaa_core::facade::AccountFence;

#[derive(Clone)]
pub(super) struct Destination(Arc<Mutex<Box<dyn Write + Send>>>);
impl Destination {
    pub fn new(stream: impl Write + Send + 'static) -> Self {
        Self(Arc::new(Mutex::new(Box::new(stream))))
    }
    fn write(&self, bytes: &[u8], scope: Option<&AccountFence>) -> io::Result<()> {
        let mut stream = self.0.lock().map_err(|_| io::Error::other("输出已停止"))?;
        // 慢管道可能排队很久。逐块校验，但不能让外部管道占住账号锁。
        AccountFence::check_delivery(scope).map_err(|_| io::Error::other("账号会话已变化"))?;
        stream.write_all(bytes)?;
        stream.flush()
    }
    pub async fn message(&self, message: String) -> Result<(), ()> {
        let dest = self.clone();
        tokio::task::spawn_blocking(move || dest.write(message.as_bytes(), None))
            .await
            .map_err(|_| ())?
            .map_err(|_| ())
    }
    fn drain(self, mut reader: OutputReader, scope: Option<&AccountFence>) -> io::Result<()> {
        while let Some(chunk) = reader.read()? {
            if let Err(error) = self.write(&chunk.bytes, scope) {
                reader.fail();
                return Err(error);
            }
            reader.acknowledge();
        }
        self.write(&[], scope)
    }
}

/// 两条流分别消费，只有实际写入、刷新后才确认，避免慢管道阻塞 Tokio 调度。
pub(super) async fn deliver(
    control: &CommandControl,
    stdout: Destination,
    stderr: Destination,
    scope: Option<AccountFence>,
    render: impl FnOnce(&mut io::BufWriter<&mut OutputWriter>, &mut OutputWriter) -> i32
    + Send
    + 'static,
) -> Result<i32, ()> {
    let cleanup;
    let control = if control.check().is_err() {
        cleanup = control.cleanup();
        &cleanup
    } else {
        control
    };
    let (mut out, out_reader) = bounded_output(control.clone());
    let (mut err, err_reader) = bounded_output(control.clone());
    let producer = tokio::task::spawn_blocking(move || {
        let mut out = io::BufWriter::new(&mut out);
        let code = render(&mut out, &mut err);
        out.flush().map(|()| code)
    });
    let output_scope = scope.clone();
    let diagnostic_scope = scope.clone();
    let output =
        tokio::task::spawn_blocking(move || stdout.drain(out_reader, output_scope.as_ref()));
    let diag =
        tokio::task::spawn_blocking(move || stderr.drain(err_reader, diagnostic_scope.as_ref()));
    let done = async {
        match tokio::join!(producer, output, diag) {
            (Ok(Ok(code)), Ok(Ok(())), Ok(Ok(()))) => {
                AccountFence::check_delivery(scope.as_ref()).map_err(|_| ())?;
                if code == 0 {
                    control.check().map_err(|_| ())?;
                }
                Ok(code)
            }
            _ => Err(()),
        }
    };
    tokio::pin!(done);
    tokio::select! {
        code = &mut done => code,
        _ = control.run(std::future::pending::<()>()) => {
            tokio::time::timeout(Duration::from_secs(2), done).await.unwrap_or(Err(()))
        }
    }
}

fn human(out: &mut impl Write, value: &Value, indent: usize) -> io::Result<()> {
    match value {
        Value::Object(fields) if !fields.is_empty() => {
            for (key, v) in fields {
                write!(out, "{:indent$}{key}", "")?;
                nested(out, v, indent)?;
            }
            Ok(())
        }
        Value::Array(values) if !values.is_empty() => {
            for (i, v) in values.iter().enumerate() {
                write!(out, "{:indent$}{}.", "", i + 1)?;
                nested(out, v, indent)?;
            }
            Ok(())
        }
        Value::String(s) => writeln!(out, "{s}"),
        _ => writeln!(out, "{value}"),
    }
}
fn nested(out: &mut impl Write, value: &Value, indent: usize) -> io::Result<()> {
    if value.as_object().is_some_and(|obj| !obj.is_empty())
        || value.as_array().is_some_and(|items| !items.is_empty())
    {
        writeln!(out)?;
        human(out, value, indent + 2)
    } else {
        write!(out, "  ")?;
        human(out, value, 0)
    }
}

pub(super) fn render(
    envelope: &CliJsonEnvelope,
    json: bool,
    out: &mut impl Write,
    err: &mut impl Write,
) -> io::Result<()> {
    if json {
        serde_json::to_writer(&mut *out, envelope)?;
        return writeln!(out);
    }
    if let Some(data) = &envelope.data {
        if data.is_null() && envelope.error.is_none() {
            writeln!(out, "操作完成")?;
        } else {
            human(out, data, 0)?;
        }
    }
    if let Some(meta) = &envelope.meta
        && meta.used_fallback
    {
        writeln!(
            err,
            "路线已切换：{:?} → {:?}",
            meta.initial_route, meta.resolved_route
        )?;
    }
    if let Some(error) = &envelope.error {
        writeln!(err, "{}：{}", error.code, error.message)?;
    }
    Ok(())
}
