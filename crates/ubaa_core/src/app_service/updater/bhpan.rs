//! 只读公开分享。临时授权仅用于本次分享的 efast 请求。

use super::{Error, UpdateAsset};
use crate::features::bhpan::wire::{EFAST, LINKS};
use reqwest::{Client, RequestBuilder, header::SET_COOKIE};
use serde_json::{Value, json};
use url::Url;
use zeroize::Zeroizing;

fn unavailable() -> Error {
    Error::BhpanUnavailable("北航云盘公开分享暂不可用".into())
}

async fn read_json(request: RequestBuilder) -> Result<Value, Error> {
    let response = request.send().await.map_err(|_| unavailable())?;
    if !response.status().is_success() {
        return Err(unavailable());
    }
    let body = response.bytes().await.map_err(|_| unavailable())?;
    serde_json::from_slice(&body).map_err(|_| unavailable())
}

async fn token(client: &Client, origin: &str, id: &str) -> Result<Zeroizing<String>, Error> {
    let info = read_json(client.get(format!("{origin}{LINKS}/links/{id}"))).await?;
    if info["password_required"] != false {
        return Err(unavailable());
    }
    let page = client
        .get(format!("{origin}/link/{id}"))
        .send()
        .await
        .map_err(|_| unavailable())?;
    if !matches!(page.status().as_u16(), 200 | 302) {
        return Err(unavailable());
    }
    let prefix = format!("link_token:{id}=");
    page.headers()
        .get_all(SET_COOKIE)
        .iter()
        .find_map(|header| {
            let value = header
                .to_str()
                .ok()?
                .strip_prefix(&prefix)?
                .split(';')
                .next()?;
            (!value.is_empty()).then(|| Zeroizing::new(value.to_owned()))
        })
        .ok_or_else(unavailable)
}

fn unique_id(items: &Value, name: &str, size: Option<u64>) -> Result<String, Error> {
    let mut matches = items
        .as_array()
        .ok_or_else(unavailable)?
        .iter()
        .filter(|item| item["name"] == name);
    let item = matches.next().ok_or_else(unavailable)?;
    if matches.next().is_some() || size.is_some_and(|n| item["size"].as_u64() != Some(n)) {
        return Err(unavailable());
    }
    item["docid"]
        .as_str()
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .ok_or_else(unavailable)
}

pub(super) fn direct_url(value: &Value, origin: &str) -> Result<Url, Error> {
    let [method, address] = value["authrequest"]
        .as_array()
        .ok_or_else(unavailable)?
        .as_slice()
    else {
        return Err(unavailable());
    };
    let url = Url::parse(address.as_str().ok_or_else(unavailable)?).map_err(|_| unavailable())?;
    if method != "GET"
        || url.origin().ascii_serialization() != origin
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return Err(unavailable());
    }
    Ok(url)
}

pub(super) async fn resolve(
    client: &Client,
    origin: &str,
    asset: &UpdateAsset,
) -> Result<Url, Error> {
    let token = token(client, origin, &asset.bhpan.share_id).await?;
    let endpoint = format!("{origin}{EFAST}");
    let entries = read_json(
        client
            .get(format!("{endpoint}/entry-item"))
            .bearer_auth(token.as_str()),
    )
    .await?;
    let [entry] = entries.as_array().ok_or_else(unavailable)?.as_slice() else {
        return Err(unavailable());
    };
    let mut parent = entry["id"]
        .as_str()
        .filter(|s| !s.is_empty())
        .ok_or_else(unavailable)?
        .to_owned();
    let post = |path: &str, body: Value| {
        read_json(
            client
                .post(format!("{endpoint}/{path}"))
                .bearer_auth(token.as_str())
                .header("Content-Type", "application/json")
                .body(body.to_string()),
        )
    };
    let list = |id: &str| post("dir/list", json!({"by":"name","docid":id,"sort":"asc"}));
    for name in &asset.bhpan.directory {
        parent = unique_id(&list(&parent).await?["dirs"], name, None)?;
    }
    let file = unique_id(
        &list(&parent).await?["files"],
        &asset.name,
        Some(asset.size_bytes),
    )?;
    let response = post(
        "file/osdownload",
        json!({"docid":file,"authtype":"QUERY_STRING"}),
    )
    .await?;
    direct_url(&response, origin)
}
