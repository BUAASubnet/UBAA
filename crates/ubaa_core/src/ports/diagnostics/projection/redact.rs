use super::HIDDEN;
use chrono::NaiveDate;
use regex::{Captures, Regex};
use std::borrow::Cow;
use std::sync::LazyLock;

pub(super) fn normalized(key: &str) -> String {
    key.replace(['-', '_'], "").to_ascii_lowercase()
}

pub(super) fn sensitive(key: &str) -> bool {
    personal_key(key)
        || key.contains("csrf")
        || matches!(
            key,
            "password"
                | "passwd"
                | "pwd"
                | "secret"
                | "secretkey"
                | "token"
                | "accesstoken"
                | "refreshtoken"
                | "idtoken"
                | "jwt"
                | "ticket"
                | "cookie"
                | "setcookie"
                | "session"
                | "sessionid"
                | "jsessionid"
                | "castgc"
                | "authorization"
                | "apikey"
                | "accesskey"
                | "auth"
                | "sign"
                | "signature"
                | "signsecret"
                | "nonce"
                | "viewstate"
                | "viewstategenerator"
                | "viewstateencrypted"
                | "eventvalidation"
                | "lockcode"
                | "opencode"
                | "pwdcode"
                | "originalimagebase64"
                | "jigsawimagebase64"
                | "captchaverification"
                | "captchapointjson"
                | "captchatoken"
                | "captchasecretkey"
                | "captchaimage"
                | "verifycode"
                | "verificationcode"
                | "smscode"
                | "otp"
                | "lt"
                | "execution"
                | "avatartoken"
                | "playurl"
                | "videourl"
                | "audiourl"
                | "streamurl"
                | "downloadurl"
                | "uploadurl"
                | "signedurl"
                | "presignedurl"
                | "authrequest"
                | "authrequests"
                | "liveurl"
                | "pptimgurl"
                | "previewurl"
                | "authkey"
                | "captchaid"
                | "sig"
                | "xamzsignature"
                | "xosssignature"
                | "xamzsecuritytoken"
                | "securitytoken"
        )
}

fn personal_key(key: &str) -> bool {
    matches!(
        key,
        "realname"
            | "studentname"
            | "stuname"
            | "xm"
            | "username"
            | "loginname"
            | "nickname"
            | "account"
            | "user"
            | "uid"
            | "userid"
            | "useruuid"
            | "orderuserid"
            | "orderuid"
            | "ordername"
            | "orderuuid"
            | "tradeno"
            | "activitycontent"
            | "stuid"
            | "schoolid"
            | "studentid"
            | "studentno"
            | "xh"
            | "xgh"
            | "yhdm"
            | "employeeid"
            | "employeenumber"
            | "phone"
            | "mobile"
            | "phonenumber"
            | "tel"
            | "telephone"
            | "email"
            | "mail"
            | "idcard"
            | "idcardnumber"
            | "idcardno"
            | "sfzh"
            | "zjhm"
            | "cardno"
            | "bankcard"
            | "address"
            | "homeaddress"
            | "hidcusname"
            | "hidcusphone"
            | "hidcusidnumber"
            | "inplinkman"
            | "inpphone"
            | "detailaddress"
            | "joiners"
            | "openid"
            | "unionid"
            | "szlogonname"
            | "lecturername"
            | "teachername"
            | "student"
            | "personsn"
            | "avatar"
            | "avatarurl"
            | "picurl"
            | "userimg"
            | "mac"
            | "usermac"
            | "macaddress"
            | "examseatno"
    )
}

pub(super) fn query_key(key: &str, repair: bool) -> bool {
    let key = normalized(key);
    sensitive(&key)
        || (repair && matches!(key.as_str(), "c" | "fid" | "billno" | "billid"))
        || matches!(
            key.as_str(),
            "st" | "sid"
                | "key"
                | "code"
                | "name"
                | "cypt"
                | "stamp"
                | "loginchallenge"
                | "targetpageurl"
                | "identifier"
                | "filename"
                | "relativepath"
                | "pn"
        )
}

static CREDENTIAL: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(concat!(
        r"eyJ[A-Za-z0-9_-]*\.eyJ[A-Za-z0-9_-]*\.[A-Za-z0-9_-]+|ST-[A-Za-z0-9._-]+|",
        r"(?i:bearer\s+[a-z0-9._~+/=-]+|(?:set-cookie|cookie|authorization)\s*:\s*[^\r\n<]+)|",
        r"[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}"
    ))
    .unwrap()
});
static REPAIR_REFERENCE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(concat!(
        r#"(?i)(\bDownloadPhoto/)[^\s<>"'?]+|"#,
        r#"(\b(?:GoComment|GoViewProcess|DownloadImage)\s*\()[^)]*|"#,
        r#"(\bpn\s*=\s*)(?:"[^"]*"|'[^']*'|[^\s&;<>"',)]+)"#,
    ))
    .unwrap()
});

static QUERY: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"([?&](?:amp;)?)([a-zA-Z0-9_-]+)=[^\s&<>"']+"#).unwrap());
static ASSIGNMENT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"(?i)([a-z_][a-z0-9_-]*)(\s*=\s*|["']\s*:\s*)("[^"]*"|'[^']*'|[^\s&;<>"']+)"#)
        .unwrap()
});
static DIGITS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[0-9]{11,}[Xx]?").unwrap());
static MAC: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"[0-9A-Fa-f]+(?:[:-][0-9A-Fa-f]+){5,}").unwrap());

pub(super) fn personal_number(value: &str) -> bool {
    let digits = value.trim_end_matches(['X', 'x']);
    (digits.len() == 11 && digits.starts_with('1') && matches!(digits.as_bytes()[1], b'3'..=b'9'))
        || (value.len() == 18 && NaiveDate::parse_from_str(&value[6..14], "%Y%m%d").is_ok())
}

fn mac_address(value: &str) -> bool {
    let bytes = value.as_bytes();
    if bytes.len() != 17 {
        return false;
    }
    let sep = bytes[2];
    if !matches!(sep, b'-' | b':') {
        return false;
    }
    bytes.iter().enumerate().all(|(index, byte)| {
        if index % 3 == 2 {
            *byte == sep
        } else {
            byte.is_ascii_hexdigit()
        }
    })
}

pub(super) fn text(value: &str, pii: &[String]) -> String {
    markup_text(value, pii, false)
}

pub(super) fn markup_text(value: &str, pii: &[String], repair: bool) -> String {
    let references = if repair {
        REPAIR_REFERENCE.replace_all(value, |parts: &Captures<'_>| {
            let (_, [prefix]) = parts.extract();
            format!("{prefix}{HIDDEN}")
        })
    } else {
        Cow::Borrowed(value)
    };
    let urls = QUERY.replace_all(&references, |parts: &Captures<'_>| {
        if query_key(&parts[2], repair) {
            format!("{}{}={HIDDEN}", &parts[1], &parts[2])
        } else {
            parts[0].to_owned()
        }
    });
    let clean = CREDENTIAL.replace_all(&urls, HIDDEN);
    let assigned = ASSIGNMENT.replace_all(&clean, |parts: &Captures<'_>| {
        if sensitive(&normalized(&parts[1])) {
            format!("{}{}{HIDDEN}", &parts[1], &parts[2])
        } else {
            parts[0].to_owned()
        }
    });
    let mac_redacted = MAC.replace_all(&assigned, |parts: &Captures<'_>| {
        if mac_address(&parts[0]) {
            HIDDEN.to_owned()
        } else {
            parts[0].to_owned()
        }
    });
    let mut result = DIGITS
        .replace_all(&mac_redacted, |parts: &Captures<'_>| {
            if personal_number(&parts[0]) {
                HIDDEN.to_owned()
            } else {
                parts[0].to_owned()
            }
        })
        .into_owned();
    for value in pii {
        if result.contains(value) {
            result = result.replace(value, HIDDEN);
        }
    }
    result
}
