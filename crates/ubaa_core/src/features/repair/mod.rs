//! 随手拍（校园报修、咨询诉求与评价）协议实现。

mod http;
mod image;
mod parser;
pub(crate) mod read;
pub(crate) mod write;

#[cfg(test)]
mod tests;
