//! 单文件表单。云打印的文本字段在文件之后，打卡和作业的字段在文件之前。

use crate::ports::{HttpFileRange, HttpRequest};
use percent_encoding::percent_encode_byte;
use rand::{RngExt as _, distr::Alphanumeric};
use std::io::{self, SeekFrom, Write as _};
use tokio::{
    fs::File,
    io::{AsyncReadExt as _, AsyncSeekExt as _},
};

pub(super) struct Multipart<'a, T> {
    pub before: &'a [(&'a str, T)],
    pub name: &'a str,
    pub filename: &'a str,
    pub mime: &'a str,
    pub after: &'a [(&'a str, T)],
}

// 文件名保留原始 UTF-8，只转义会干扰头字段的字符。
fn quoted(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for ch in value.chars() {
        if ch.is_ascii_control() || matches!(ch, '"' | '\\') {
            out.push_str(percent_encode_byte(u8::try_from(ch).expect("ASCII 字符")));
        } else {
            out.push(ch);
        }
    }
    out
}

impl<T: AsRef<str>> Multipart<'_, T> {
    fn boundary(&self, bytes: &[u8]) -> String {
        loop {
            let boundary: String = rand::rng()
                .sample_iter(Alphanumeric)
                .take(48)
                .map(char::from)
                .collect();
            let mut fields = self.before.iter().chain(self.after);
            if fields.any(|(_, value)| value.as_ref().contains(&boundary))
                || self.filename.contains(&boundary)
            {
                continue;
            }
            // 字母数字串是正则字面量，按字节搜索无需将二进制文件转成文本。
            if !regex::bytes::Regex::new(&boundary)
                .expect("字母数字边界")
                .is_match(bytes)
            {
                return boundary;
            }
        }
    }

    fn frame(&self, url: String, bytes: &[u8]) -> (HttpRequest, Vec<u8>, Vec<u8>) {
        let boundary = self.boundary(bytes);
        let fields = |out: &mut Vec<u8>, fields: &[(&str, T)]| {
            for (key, value) in fields {
                let value = value.as_ref();
                let key = quoted(key);
                write!(out, "--{boundary}\r\nContent-Disposition: form-data; name=\"{key}\"\r\n\r\n{value}\r\n").expect("写入内存");
            }
        };
        let mut head = Vec::new();
        fields(&mut head, self.before);
        let name = quoted(self.name);
        let filename = quoted(self.filename);
        let mime = quoted(self.mime);
        write!(head, "--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"; filename=\"{filename}\"\r\nContent-Type: {mime}\r\n\r\n").expect("写入内存");
        let mut tail = b"\r\n".to_vec();
        fields(&mut tail, self.after);
        write!(tail, "--{boundary}--\r\n").expect("写入内存");
        let request = HttpRequest::post(url, vec![]).with_header(
            "Content-Type",
            format!("multipart/form-data; boundary={boundary}"),
        );
        (request, head, tail)
    }

    pub(super) fn post(&self, url: String, bytes: &[u8]) -> HttpRequest {
        let (mut request, mut body, tail) = self.frame(url, bytes);
        body.reserve_exact(bytes.len() + tail.len());
        body.extend_from_slice(bytes);
        body.extend_from_slice(&tail);
        request.body = body;
        request
    }

    pub(super) async fn file_part(
        &self,
        url: String,
        file: &mut File,
        offset: u64,
        length: u64,
    ) -> io::Result<(HttpRequest, HttpFileRange)> {
        // 仅检查当前分片的边界，发送仍由传输层按文件区间流式读取。
        file.seek(SeekFrom::Start(offset)).await?;
        let mut bytes = vec![0; usize::try_from(length).map_err(io::Error::other)?];
        file.read_exact(&mut bytes).await?;
        let (request, head, tail) = self.frame(url, &bytes);
        Ok((
            request,
            HttpFileRange {
                file: file.try_clone().await?.into_std().await,
                offset,
                length,
                framing: Some((head, tail)),
            },
        ))
    }
}

#[test]
fn 表单转义头参数且保留二进制和字段顺序() {
    let form = Multipart {
        before: &[("a\"", "开头")],
        name: "file",
        filename: "测\"试\r\n.pdf",
        mime: "application/pdf",
        after: &[("b", "结尾")],
    };
    let request = form.post(String::new(), &[0, 255]);
    let boundary = request.headers["Content-Type"]
        .strip_prefix("multipart/form-data; boundary=")
        .unwrap();
    let mut expected = format!("--{boundary}\r\nContent-Disposition: form-data; name=\"a%22\"\r\n\r\n开头\r\n--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"测%22试%0D%0A.pdf\"\r\nContent-Type: application/pdf\r\n\r\n").into_bytes();
    expected.extend([0, 255]);
    expected.extend(format!("\r\n--{boundary}\r\nContent-Disposition: form-data; name=\"b\"\r\n\r\n结尾\r\n--{boundary}--\r\n").as_bytes());
    assert_eq!(request.body, expected);
}
