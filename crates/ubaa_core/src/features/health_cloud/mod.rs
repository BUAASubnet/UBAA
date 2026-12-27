//! 健康云的有界 GET 链和成绩解析。
mod parser;
use self::parser::parse;
use crate::domain::{ConnectionMode, HealthCloudPage};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::features::http::{
    self,
    AuthRedirectStep::{Continue, Done},
};
use crate::runtime::ClientRuntime;
use url::Url;

pub(crate) const HOST: &str = "10.212.28.38";
const SCORE: &str = "http://10.212.28.38/main.php?module=stu&title=stu_ht_score";
const SERVICE: &str = "http://10.212.28.38/index.php?module=user&title=logout";

fn score_url(year: Option<&str>) -> Url {
    let mut url = Url::parse(SCORE).expect("固定的健康云成绩 URL");
    if let Some(year) = year {
        url.query_pairs_mut().append_pair("year", year);
    }
    url
}

fn year_label(key: &str) -> Option<u16> {
    let (years, term) = key.split_once('_')?;
    let (start, end) = years.split_once('-')?;
    if start.len() != 4 || end.len() != 4 || term.len() != 1 || !term.as_bytes()[0].is_ascii_digit()
    {
        return None;
    }
    let start: u16 = start.parse().ok()?;
    let end: u16 = end.parse().ok()?;
    (start > 0 && start + 1 == end).then_some(start)
}

fn business_path(url: &Url) -> bool {
    match url.path() {
        "/main.php" => {
            url.query().is_none() || {
                let params: Vec<_> = url.query_pairs().collect();
                matches!(&params[..], [module, title] | [module, title, _]
                    if module.0 == "module" && module.1 == "stu" &&
                    title.0 == "title" && title.1 == "stu_ht_score")
                    && params
                        .get(2)
                        .is_none_or(|(k, v)| k == "year" && year_label(v).is_some())
            }
        }
        "/index.php" => {
            let params: Vec<_> = url.query_pairs().collect();
            matches!(&params[..], [module, title] | [module, title, _]
                if module.0 == "module" && module.1 == "user" &&
                title.0 == "title" && title.1 == "logout")
                && params
                    .get(2)
                    .is_none_or(|(k, v)| k == "ticket" && !v.is_empty())
        }
        _ => false,
    }
}

#[track_caller]
fn invalid() -> UbaaError {
    UbaaError::new(
        ErrorCode::UpstreamChanged,
        ErrorKind::Upstream,
        false,
        "健康云返回了无法识别的页面",
    )
}

fn redirect(current: &Url, location: &str, mode: ConnectionMode) -> Result<Url> {
    let mut url = http::resolve_auth_redirect_url(current.as_str(), location, mode, false)
        .map_err(|_| invalid())?;
    http::upgrade_sso_http(&mut url);
    if url.fragment().is_some() {
        return Err(invalid());
    }
    if crate::connection::is_valid_auth_target(&url, &[HOST], false, &[])
        && url.scheme() == "http"
        && business_path(&url)
    {
        return Ok(url);
    }
    if crate::connection::is_valid_auth_target(&url, &["sso.buaa.edu.cn"], true, &[])
        && url.path() == "/login"
    {
        let service = url.query_pairs().find(|(k, _)| k == "service");
        let valid = service.is_some_and(|(_, value)| {
            http::unwrap_route_target(&value, mode).is_ok_and(|url| url.as_str() == SERVICE)
        });
        if valid {
            return Ok(url);
        }
    }
    Err(invalid())
}

pub(crate) async fn get(
    runtime: &mut ClientRuntime,
    year: Option<&str>,
) -> Result<HealthCloudPage> {
    super::require_session(runtime)?;
    if year.is_some_and(|year| year_label(year).is_none()) {
        return Err(UbaaError::new(
            ErrorCode::InvalidInput,
            ErrorKind::Input,
            false,
            "体测年份无效",
        ));
    }
    let requested = score_url(year);
    let mode = runtime.mode();
    http::follow_auth_redirects(
        runtime,
        requested.clone(),
        &[],
        10,
        ClientRuntime::ensure_session_revision,
        |target, expected, response| {
            if response.final_url != expected {
                return Err(invalid());
            }
            if http::is_redirect_status(response.status) {
                let location = response.header_first("location").ok_or_else(invalid)?;
                let current = Url::parse(expected).map_err(|_| invalid())?;
                let mut next = redirect(&current, location, mode)?;
                // CAS 回调返回首页，保留调用者所选年份。
                if next.host_str() == Some(HOST) && next.path() == "/main.php" {
                    next.clone_from(&requested);
                }
                return Ok(Continue(next));
            }
            if response.status != 200 {
                return Err(
                    http::http_status_error(response, "健康云").with_business_authentication()
                );
            }
            if target == &requested {
                return parse(&super::body(response), year, expected).map(Done);
            }
            Err(invalid())
        },
    )
    .await?
    .ok_or_else(invalid)
}

#[cfg(test)]
mod tests;
