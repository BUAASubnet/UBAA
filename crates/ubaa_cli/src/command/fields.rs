use crate::ops::OpSpec;
use clap::{
    Arg, ArgAction, Command,
    builder::{BoolValueParser, PossibleValuesParser, StringValueParser, TypedValueParser},
};
use serde_json::Value;
use std::path::PathBuf;

#[derive(Clone, Copy)]
enum Field<'a> {
    Text(Option<&'a [Value]>),
    Integer,
    Number,
    Boolean,
    Object,
    StringOrObject,
    Array(&'a Value),
}

fn field<'a>(root: &'a Value, schema: &'a Value) -> Field<'a> {
    if let Some(target) = schema["$ref"]
        .as_str()
        .and_then(|r| r.strip_prefix('#'))
        .and_then(|p| root.pointer(p))
    {
        return field(root, target);
    }
    if let Some(options) = schema["anyOf"]
        .as_array()
        .or_else(|| schema["oneOf"].as_array())
    {
        let mut variants = options
            .iter()
            .filter(|s| s["type"] != "null" && s.get("const") != Some(&Value::Null));
        if let Some(first) = variants.next()
            && variants.next().is_none()
        {
            return field(root, first);
        }
        if options
            .iter()
            .all(|s| s["const"].is_string() || s["type"] == "null")
        {
            return Field::Text(Some(options));
        }
        if options
            .iter()
            .any(|s| s["type"] == "string" || s["const"].is_string())
            && options.iter().any(|s| s["type"] == "object")
        {
            return Field::StringOrObject;
        }
    }
    let ty = &schema["type"];
    match ty.as_str().or_else(|| {
        ty.as_array()?
            .iter()
            .filter_map(Value::as_str)
            .find(|v| *v != "null")
    }) {
        Some("boolean") => Field::Boolean,
        Some("integer") => Field::Integer,
        Some("number") => Field::Number,
        Some("array") => Field::Array(&schema["items"]),
        Some("string") => Field::Text(schema["enum"].as_array().map(Vec::as_slice)),
        _ => Field::Object,
    }
}

fn parse_number(s: &str, integer: bool) -> Result<Value, &'static str> {
    match serde_json::from_str::<Value>(s) {
        Ok(v) if v.is_i64() || v.is_u64() || (!integer && v.is_number()) => Ok(v),
        _ => Err("需要有效的 JSON 数字"),
    }
}

fn array(s: &str) -> Result<Value, &'static str> {
    serde_json::from_str::<Vec<Value>>(s)
        .map(Value::Array)
        .map_err(|_| "需要 JSON 数组")
}

fn argument(root: &Value, name: &str, schema: &Value) -> Arg {
    let arg = Arg::new(name.to_owned()).long(name.replace('_', "-"));
    match field(root, schema) {
        Field::Boolean => arg
            .num_args(0..=1)
            .default_missing_value("true")
            .value_parser(BoolValueParser::new().map(Value::Bool)),
        Field::Integer => arg
            .value_name("INT")
            .allow_negative_numbers(true)
            .value_parser(|s: &str| parse_number(s, true)),
        Field::Number => arg
            .value_name("NUMBER")
            .allow_negative_numbers(true)
            .value_parser(|s: &str| parse_number(s, false)),
        Field::Text(Some(values)) => {
            let choices = values
                .iter()
                .filter_map(|v| v.as_str().or_else(|| v["const"].as_str()))
                .map(str::to_owned)
                .collect::<Vec<_>>();
            arg.value_parser(PossibleValuesParser::new(choices).map(Value::String))
        }
        Field::Text(None) => arg.value_parser(StringValueParser::new().map(Value::String)),
        Field::StringOrObject => arg.value_name("NAME|JSON").value_parser(|s: &str| {
            if s.trim_start().starts_with(['{', '"']) {
                serde_json::from_str::<Value>(s).map_err(|_| "需要名称或 JSON 对象")
            } else {
                Ok(Value::String(s.to_owned()))
            }
        }),
        Field::Object => arg.value_name("JSON").value_parser(|s: &str| {
            serde_json::from_str::<serde_json::Map<String, Value>>(s)
                .map(Value::Object)
                .map_err(|_| "需要 JSON 对象")
        }),
        Field::Array(items) => {
            let item = field(root, items);
            if matches!(
                item,
                Field::Object | Field::StringOrObject | Field::Array(_)
            ) {
                return arg.value_name("JSON").value_parser(array);
            }
            let numeric = matches!(item, Field::Integer | Field::Number);
            let integer = matches!(item, Field::Integer);
            let boolean = matches!(item, Field::Boolean);
            arg.action(ArgAction::Append)
                .value_name("VAL")
                .allow_negative_numbers(numeric)
                .value_parser(move |s: &str| {
                    if s.trim_start().starts_with('[') {
                        if numeric || boolean {
                            return array(s);
                        }
                        if let Ok(items) = serde_json::from_str::<Vec<String>>(s) {
                            return Ok(Value::from(items));
                        }
                    }
                    let value = if numeric {
                        parse_number(s, integer)?
                    } else if boolean {
                        Value::Bool(s.parse().map_err(|_| "需要布尔值")?)
                    } else {
                        Value::String(s.to_owned())
                    };
                    Ok(Value::Array(vec![value]))
                })
        }
    }
}

pub(super) fn arguments(mut cmd: Command, spec: &OpSpec) -> Command {
    let schema = (spec.input_schema)();
    let Some(props) = schema["properties"].as_object().filter(|p| !p.is_empty()) else {
        return cmd;
    };
    if props.contains_key("passphrase_stdin") {
        cmd = cmd.arg(
            Arg::new("passphrase_stdin")
                .long("passphrase-stdin")
                .required(true)
                .action(ArgAction::SetTrue)
                .help("从标准输入读取一行同步口令"),
        );
        if let Some(id) = props.get("vault_id") {
            cmd = cmd.arg(argument(&schema, "vault_id", id));
        }
        return cmd;
    }
    cmd = cmd
        .arg(
            Arg::new("input")
                .long("input")
                .value_name("PATH|-")
                .value_parser(clap::value_parser!(PathBuf))
                .help("从文件或标准输入读取 JSON 对象，单项参数优先"),
        )
        .arg(
            Arg::new("input-json")
                .long("input-json")
                .value_name("JSON")
                .conflicts_with("input")
                .help("直接传入 JSON 对象，单项参数优先"),
        );
    for (name, value) in props {
        let mut arg = argument(&schema, name, value);
        if matches!(
            (spec.id, name.as_str()),
            ("bhpan.search", "keyword") | ("bhpan.revisions" | "bhpan.restore_revision", "path")
        ) {
            cmd = cmd.arg(
                Arg::new(format!("positional_{name}"))
                    .index(1)
                    .value_name(name.to_uppercase())
                    .conflicts_with(name.clone())
                    .value_parser(StringValueParser::new().map(Value::String)),
            );
            arg = arg.hide(true);
        }
        if spec.id == "sync.pref.set" && name == "value" {
            arg = arg.value_parser(|s: &str| -> Result<Value, &'static str> {
                serde_json::from_str(s).or_else(|_| Ok(Value::String(s.into())))
            });
        }
        let required = schema["required"]
            .as_array()
            .is_some_and(|names| names.iter().any(|n| n == name));
        let description = value["description"].as_str().unwrap_or_default();
        let help = match (required, description) {
            (true, "") => "必填".into(),
            (true, text) => format!("必填。{text}"),
            (false, text) => text.to_owned(),
        };
        if !help.is_empty() {
            arg = arg.help(help);
        }
        cmd = cmd.arg(arg);
    }
    if props.contains_key("password") {
        cmd = cmd.arg(
            Arg::new("password-stdin")
                .long("password-stdin")
                .conflicts_with("password")
                .action(ArgAction::SetTrue)
                .help("从标准输入读取一行密码"),
        );
    }
    if spec.id == "auth.login" {
        cmd = cmd.arg(
            Arg::new("username-stdin")
                .long("username-stdin")
                .conflicts_with("username")
                .action(ArgAction::SetTrue)
                .help("从标准输入读取一行用户名，先于密码"),
        );
    }
    cmd
}
