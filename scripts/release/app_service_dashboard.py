#!/usr/bin/env python3
"""生成应用服务使用情况看板与维护者错误诊断看板的 Grafana JSON。

公开使用情况看板使用只读数据源 `ubaa-postgres`（不接触 `error_samples`），
维护者错误诊断看板使用独立的只读数据源 `ubaa-diagnostics`（仅查询
`active_days`、`counter_days`、`error_days`、`error_samples`）。
部署步骤见 docs/runbooks/app-service.md。
"""
import argparse
import json
from pathlib import Path
import sys

DS = {"type": "grafana-postgresql-datasource", "uid": "ubaa-postgres"}
DIAGNOSTICS_DS = {"type": "grafana-postgresql-datasource", "uid": "ubaa-diagnostics"}

# 柔和协调的分类色（深浅主题均清晰可辨）与克制的语义状态色
C = ["#4C9AFF", "#F59E0B", "#10B981", "#8B5CF6", "#06B6D4", "#EC4899", "#6366F1", "#EF4444"]
GOOD, WARN, CRIT, MUTED = "#22C55E", "#F59E0B", "#F43F5E", "#64748B"

# 时间范围统一使用 Grafana 后端展开的 Unix 秒宏，避免前端变量依赖。
FROM_MS = "($__unixEpochFrom()::bigint*1000)"
TO_MS = "($__unixEpochTo()::bigint*1000)"
FROM = "to_char(to_timestamp($__unixEpochFrom()) AT TIME ZONE 'Asia/Shanghai', 'YYYY-MM-DD')"
TO = "to_char(to_timestamp($__unixEpochTo()) AT TIME ZONE 'Asia/Shanghai', 'YYYY-MM-DD')"
TODAY = "to_char(now() AT TIME ZONE 'Asia/Shanghai', 'YYYY-MM-DD')"
YESTERDAY = "to_char((now() AT TIME ZONE 'Asia/Shanghai')::date - 1, 'YYYY-MM-DD')"
RANGE = f"day BETWEEN {FROM} AND {TO}"

DAYS = (
    f"WITH RECURSIVE d(day) AS ("
    f"SELECT {FROM} UNION ALL "
    f"SELECT to_char(day::date + 1, 'YYYY-MM-DD') FROM d WHERE day < LEAST({TO}, {TODAY}))"
)
TS = "(extract(epoch FROM (d.day || 'T00:00:00+08:00')::timestamptz) * 1000)::bigint AS time"

# 覆盖 docs/contracts/app-service.schema.json 中的全部功能。
FEATURES = [
    ("schedule", "课表"),
    ("exam", "考试"),
    ("grades", "成绩"),
    ("bykc", "博雅课程"),
    ("classroom", "空教室"),
    ("spoc", "SPOC 作业"),
    ("judge", "希冀作业"),
    ("libbook", "图书馆"),
    ("signin", "每日课程"),
    ("cgyy", "场馆预约"),
    ("hangzhou_cgyy", "杭州场馆"),
    ("ygdk", "阳光打卡"),
    ("evaluation", "评教"),
    ("cloud_print", "云打印"),
    ("bhpan", "北航云盘"),
    ("mail", "校园邮箱"),
    ("ihome", "iHome"),
    ("portal", "校园门户"),
    ("network", "校园网络"),
    ("finance", "校园财务"),
    ("dormitory", "宿舍电费"),
    ("health_cloud", "健康云"),
    ("library_loans", "馆藏借阅"),
    ("repair", "随手拍"),
    ("assistant", "校园助手"),
    ("agenda", "日程与日历"),
    ("course_hub", "学习汇总"),
    ("app_update", "应用更新"),
    ("widget", "桌面小组件"),
    ("auth", "登录"),
    ("app", "应用"),
]

PLATFORMS = [
    ("android", "Android"),
    ("ios", "iOS"),
    ("ohos", "HarmonyOS"),
    ("windows", "Windows"),
    ("macos", "macOS"),
    ("linux", "Linux"),
]
CHANNELS = [
    ("github", "GitHub"),
    ("app_store", "App Store"),
    ("app_gallery", "华为应用市场"),
]
ROUTES = [
    ("direct", "直连"),
    ("webvpn", "WebVPN"),
    ("none", "无"),
]
KIND = [
    ("network", "网络"),
    ("upstream", "上游"),
    ("authentication", "认证"),
    ("parse", "解析"),
    ("input", "输入"),
    ("internal", "内部"),
]
ERROR_EVENTS = [
    ("feature_failed", "功能失败"),
    ("write_failed", "写入失败"),
    ("auth_failed", "登录失败"),
    ("crash", "崩溃"),
]
ALL_ERROR_EVENTS = ERROR_EVENTS + [("ui_error_shown", "界面提示")]
FAILURES = "event IN (" + ", ".join(f"'{key}'" for key, _ in ERROR_EVENTS) + ")"

BUCKETS = [
    ("lt_250", "<0.25s"),
    ("lt_500", "0.25–0.5s"),
    ("lt_1000", "0.5–1s"),
    ("lt_2000", "1–2s"),
    ("lt_5000", "2–5s"),
    ("lt_10000", "5–10s"),
    ("ge_10000", "≥10s"),
]
BUCKET_ORDER = (
    "CASE bucket " + " ".join(f"WHEN '{k}' THEN {i}" for i, (k, _) in enumerate(BUCKETS)) + " END"
)


def case(col, pairs, default=None):
    body = " ".join(f"WHEN '{k}' THEN '{v}'" for k, v in pairs)
    return f"CASE {col} {body} ELSE {default or col} END"


FEAT = lambda col="feature": case(col, FEATURES)
PLAT = lambda col="platform": case(col, PLATFORMS)
CHAN = lambda col="channel": case(col, CHANNELS)
EVT = lambda col="event": case(col, ERROR_EVENTS)
ALL_EVT = lambda col="event": case(col, ALL_ERROR_EVENTS)
ROUTE_DISPLAY = (
    lambda col="route": f"CASE {col} WHEN 'direct' THEN '直连' WHEN 'webvpn' THEN 'WebVPN' ELSE '—' END"
)


def short_source(expr):
    """精简冗长公共包/crate 路径前缀，保留归属包与核心文件/行号以便表格一眼看全。"""
    step1 = f"regexp_replace({expr}, '^package:ubaa_([a-z_]+)/src/', '\\1/')"
    return f"regexp_replace({step1}, '^crates/ubaa_([a-z_]+)/src/', '\\1/')"


def semver_order(col="app_version"):
    """按 SemVer 主/次/修订号、正式版优先于预发布、构建号降序排列。"""
    core = f"NULLIF(regexp_replace(split_part(split_part({col}, '+', 1), '-', 1), '[^0-9.]', '', 'g'), '')"
    build = f"COALESCE(NULLIF(regexp_replace(split_part({col}, '+', 2), '[^0-9]', '', 'g'), ''), '0')::bigint"
    return (
        f"string_to_array({core}, '.')::int[] DESC NULLS LAST, "
        f"(position('-' IN split_part({col}, '+', 1)) = 0) DESC, "
        f"{build} DESC, {col} DESC"
    )


def match_var(col, var=None, alias=""):
    """安全的 :sqlstring 多选筛选表达式，支持单值、多值与 $__all ('__all')。"""
    name = var or col
    selected = "${" + name + ":sqlstring}"
    return f"('__all' IN ({selected}) OR {alias}{col} IN ({selected}))"


def match_vars(cols, alias=""):
    return " AND ".join(match_var(c, alias=alias) for c in cols)


def custom_var(name, label, pairs):
    return {
        "name": name,
        "label": label,
        "type": "custom",
        "multi": True,
        "includeAll": True,
        "allValue": "'__all'",
        "query": ", ".join(f"{text} : {value}" for value, text in pairs),
        "current": {"text": ["All"], "value": ["$__all"]},
        "options": [],
        "hide": 0,
    }


def query_var(name, label, query, ds):
    return {
        "name": name,
        "label": label,
        "type": "query",
        "datasource": ds,
        "query": query,
        "definition": query,
        "refresh": 2,
        "multi": True,
        "includeAll": True,
        "allValue": "'__all'",
        "current": {"text": ["All"], "value": ["$__all"]},
        "options": [],
        "hide": 0,
    }


# 7 桶分段线性插值估算中位数（秒）；tot=0 时返回 NULL。
P50_EXPR = (
    "CASE WHEN tot IS NULL OR tot = 0 THEN NULL "
    "WHEN b1 >= tot * 0.5 THEN (0.25 * (tot * 0.5 / NULLIF(b1, 0)))::double precision "
    "WHEN b1 + b2 >= tot * 0.5 THEN (0.25 + 0.25 * ((tot * 0.5 - b1) / NULLIF(b2, 0)))::double precision "
    "WHEN b1 + b2 + b3 >= tot * 0.5 THEN (0.50 + 0.50 * ((tot * 0.5 - b1 - b2) / NULLIF(b3, 0)))::double precision "
    "WHEN b1 + b2 + b3 + b4 >= tot * 0.5 THEN (1.00 + 1.00 * ((tot * 0.5 - b1 - b2 - b3) / NULLIF(b4, 0)))::double precision "
    "WHEN b1 + b2 + b3 + b4 + b5 >= tot * 0.5 THEN (2.00 + 3.00 * ((tot * 0.5 - b1 - b2 - b3 - b4) / NULLIF(b5, 0)))::double precision "
    "WHEN b1 + b2 + b3 + b4 + b5 + b6 >= tot * 0.5 THEN (5.00 + 5.00 * ((tot * 0.5 - b1 - b2 - b3 - b4 - b5) / NULLIF(b6, 0)))::double precision "
    "ELSE 10.0::double precision END"
)


def target(sql, cols, fmt="table", ref="A", ds=None):
    datasource = ds or DS
    fields = []
    for selector, label, _ in cols:
        if selector == "time":
            fields.append("to_timestamp(q.time / 1000.0) AS time")
        else:
            fields.append(f'q."{selector}" AS "{label}"')
    return {
        "refId": ref,
        "datasource": datasource,
        "editorMode": "code",
        "rawQuery": True,
        "rawSql": "SELECT " + ", ".join(fields) + " FROM (" + sql + ") q",
        "format": "time_series" if fmt == "timeseries" else "table",
        "columns": [{"selector": key, "text": label, "type": kind} for key, label, kind in cols],
    }


_id = [0]


def panel(kind, title, pos, targets, desc="", defaults=None, overrides=None, options=None,
          ds=None, **extra):
    _id[0] += 1
    p = {
        "id": _id[0],
        "type": kind,
        "title": title,
        "description": desc,
        "gridPos": dict(zip("xywh", pos)),
        "fieldConfig": {"defaults": defaults or {}, "overrides": overrides or []},
        "options": options or {},
    }
    if kind != "text":
        p["datasource"] = ds or DS
        p["targets"] = targets
        cols = [c["text"] for t in targets for c in t.get("columns", [])]
        is_long_ts = any(
            t.get("format") == "time_series"
            and any(c["type"] == "string" for c in t.get("columns", []))
            for t in targets
        )
        if len(cols) > 1 and not is_long_ts:
            p["transformations"] = [{
                "id": "organize",
                "options": {
                    "indexByName": {name: i for i, name in enumerate(cols)},
                    "excludeByName": {},
                    "renameByName": {},
                },
            }]
    p.update(extra)
    return p


def row(title, y, collapsed=False, panels=None):
    _id[0] += 1
    return {
        "id": _id[0],
        "type": "row",
        "title": title,
        "collapsed": collapsed,
        "gridPos": {"x": 0, "y": y, "w": 24, "h": 1},
        "panels": panels or [],
    }


def color_override(name, color):
    return {
        "matcher": {"id": "byName", "options": name},
        "properties": [{"id": "color", "value": {"mode": "fixed", "fixedColor": color}}],
    }


def prop_override(name, *props):
    return {
        "matcher": {"id": "byName", "options": name},
        "properties": [{"id": k, "value": v} for k, v in props],
    }


def stat(title, pos, sql, cols, color=None, desc="", unit="locale", thresholds=None,
         decimals=0, no_value="—", text_mode="value", orientation="auto",
         overrides=None, ds=None, text_sizes=None, wide_layout=True):
    defaults = {
        "unit": unit,
        "decimals": decimals,
        "noValue": no_value,
        "color": {"mode": "thresholds"} if thresholds else {"mode": "fixed", "fixedColor": color or C[0]},
    }
    if thresholds:
        defaults["thresholds"] = {"mode": "absolute", "steps": thresholds}
    opts = {
        "reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
        "colorMode": "value",
        "graphMode": "none",
        "textMode": text_mode,
        "justifyMode": "center",
        "orientation": orientation,
        "wideLayout": wide_layout,
        "showPercentChange": False,
    }
    if text_sizes:
        opts["text"] = text_sizes
    return panel(
        "stat",
        title,
        pos,
        [target(sql, cols, ds=ds)],
        desc,
        defaults,
        overrides=overrides,
        options=opts,
        ds=ds,
    )


def ts_defaults(unit="locale", draw="line", stack=False, fill=14, smooth=False,
                show_points="never", span_nulls=False):
    return {
        "unit": unit,
        "decimals": 0,
        "min": 0,
        "color": {"mode": "palette-classic"},
        "custom": {
            "drawStyle": draw,
            "lineWidth": 2,
            "fillOpacity": fill if draw == "line" else 82,
            "gradientMode": "opacity" if draw == "line" else "none",
            "lineInterpolation": "smooth" if smooth else "linear",
            "showPoints": show_points,
            "pointSize": 5,
            "spanNulls": span_nulls,
            "barAlignment": 0,
            "barWidthFactor": 0.68,
            "axisSoftMin": 0,
            "axisBorderShow": False,
            "stacking": {"mode": "normal" if stack else "none", "group": "A"},
        },
    }


TS_OPTS = {
    "legend": {"displayMode": "list", "placement": "bottom", "showLegend": True},
    "tooltip": {"mode": "multi", "sort": "desc"},
}


def live_marker_override(name, color):
    """今日实时累计点的醒目样式：独立圆点 + 虚线标记，避免与昨日完整曲线形成断崖。"""
    return prop_override(
        name,
        ("color", {"mode": "fixed", "fixedColor": color}),
        ("custom.drawStyle", "line"),
        ("custom.lineStyle", {"fill": "dash", "dash": [6, 4]}),
        ("custom.showPoints", "always"),
        ("custom.pointSize", 8),
        ("custom.fillOpacity", 0),
        ("custom.lineWidth", 2),
    )


def pie(title, pos, sql, label, colors, desc="", value="设备", ds=None,
        legend_placement="right"):
    return panel(
        "piechart",
        title,
        pos,
        [target(sql, [("name", label, "string"), ("value", value, "number")], ds=ds)],
        desc,
        {"unit": "locale", "decimals": 0, "color": {"mode": "palette-classic"}},
        [color_override(n, c) for n, c in colors.items()],
        {
            "pieType": "donut",
            "displayLabels": ["percent"],
            "reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": True},
            "legend": {
                "displayMode": "list",
                "placement": legend_placement,
                "showLegend": True,
                "values": ["percent"],
            },
            "tooltip": {"mode": "single", "sort": "none"},
        },
        ds=ds,
    )


def scroll_bar_table(title, pos, sql, label, value, color, label_width, desc="", ds=None):
    return panel(
        "table",
        title,
        pos,
        [target(sql, [("name", label, "string"), ("value", value, "number")], ds=ds)],
        desc,
        {
            "custom": {
                "align": "auto",
                "cellOptions": {"type": "auto"},
                "inspect": False,
                "filterable": False,
            },
            "unit": "locale",
            "decimals": 0,
            "min": 0,
            "noValue": "—",
        },
        [
            prop_override(
                label,
                ("custom.align", "left"),
                ("custom.width", label_width),
            ),
            prop_override(
                value,
                ("custom.cellOptions", {"type": "gauge", "mode": "basic", "valueDisplayMode": "text"}),
                ("color", {"mode": "fixed", "fixedColor": color}),
            ),
        ],
        {
            "showHeader": True,
            "cellHeight": "sm",
            "footer": {"show": False},
        },
        ds=ds,
    )


def build():
    """生成公开使用情况看板（uid: ubaa-telemetry，数据源: ubaa-postgres）。"""
    _id[0] = 0
    panels = []
    y = 0

    filt_base = lambda alias="": match_vars(("platform", "channel", "app_version"), alias)
    filt_feat = lambda alias="": match_vars(("platform", "channel", "app_version", "feature"), alias)
    filt_minute_base = lambda alias="": match_vars(("platform", "channel"), alias)
    filt_minute_feat = lambda alias="": match_vars(("platform", "channel", "feature"), alias)

    FILT_BASE = filt_base()
    FILT_FEAT = filt_feat()
    FILT_MIN_BASE = filt_minute_base()
    FILT_MIN_FEAT = filt_minute_feat()

    # ───────── Row 1: 概览 ─────────
    panels.append(row("概览", y))
    y += 1

    pair_sizes = {"titleSize": 12, "valueSize": 24}
    kpi_sizes = {"valueSize": 28}
    panels += [
        stat(
            "昨日活跃",
            (0, y, 4, 3),
            f"SELECT COUNT(DISTINCT NULLIF(user_key, '')) AS users, "
            f"COUNT(DISTINCT install_id) AS devices "
            f"FROM active_days WHERE day = {YESTERDAY} AND {FILT_BASE}",
            [("users", "用户", "number"), ("devices", "设备", "number")],
            desc="昨日（北京时间完整自然日）去重活跃用户数与活跃设备数，不受顶部时间范围影响；7 天内迟到上传仍可能小幅修订。",
            no_value="0",
            text_mode="value_and_name",
            orientation="vertical",
            wide_layout=False,
            overrides=[color_override("用户", C[0]), color_override("设备", C[2])],
            text_sizes=pair_sizes,
        ),
        stat(
            "今日实时",
            (4, y, 4, 3),
            f"SELECT COUNT(DISTINCT NULLIF(user_key, '')) AS users, "
            f"COUNT(DISTINCT install_id) AS devices "
            f"FROM active_days WHERE day = {TODAY} AND {FILT_BASE}",
            [("users", "用户", "number"), ("devices", "设备", "number")],
            desc="今日实时累计，未满 24 小时（北京时间）。客户端约每 6 小时上报一次，盘中数据会持续增长，请勿与昨日完整日活直接对比。",
            no_value="0",
            text_mode="value_and_name",
            orientation="vertical",
            wide_layout=False,
            overrides=[color_override("用户", C[0]), color_override("设备", C[2])],
            text_sizes=pair_sizes,
        ),
        stat(
            "时段活跃",
            (8, y, 4, 3),
            f"SELECT COUNT(DISTINCT NULLIF(user_key, '')) AS users, "
            f"COUNT(DISTINCT install_id) AS devices "
            f"FROM active_days WHERE {RANGE} AND {FILT_BASE}",
            [("users", "用户", "number"), ("devices", "设备", "number")],
            desc="所选时间范围内去重的活跃用户数与活跃设备数（非每日之和）。",
            no_value="0",
            text_mode="value_and_name",
            orientation="vertical",
            wide_layout=False,
            overrides=[color_override("用户", C[3]), color_override("设备", C[2])],
            text_sizes=pair_sizes,
        ),
        stat(
            "加载成功率",
            (12, y, 4, 3),
            f"SELECT COALESCE(SUM(count) FILTER (WHERE result <> 'failure'), 0)::double precision "
            f"/ NULLIF(SUM(count), 0) AS rate "
            f"FROM counter_days WHERE event = 'feature_loaded' AND feature <> 'health_cloud' "
            f"AND {RANGE} AND {FILT_FEAT}",
            [("rate", "成功率", "number")],
            desc="所选时段内功能加载非失败占比（success + empty + partial，含部分成功，不含健康云外链）。绿 ≥95%，黄 ≥90%，红 <90%。",
            unit="percentunit",
            decimals=1,
            no_value="—",
            thresholds=[
                {"color": CRIT, "value": None},
                {"color": WARN, "value": 0.90},
                {"color": GOOD, "value": 0.95},
            ],
            text_sizes=kpi_sizes,
        ),
        stat(
            "无崩溃率",
            (16, y, 4, 3),
            f"WITH a AS (SELECT COUNT(DISTINCT install_id) AS n FROM active_days WHERE {RANGE} AND {FILT_BASE}), "
            f"c AS (SELECT COUNT(DISTINCT install_id) AS n FROM error_days WHERE event = 'crash' AND {RANGE} AND {FILT_BASE}) "
            f"SELECT CASE WHEN a.n = 0 THEN NULL "
            f"ELSE GREATEST(0.0, LEAST(1.0, 1.0 - c.n::double precision / a.n)) END AS rate FROM a, c",
            [("rate", "无崩溃率", "number")],
            desc="所选时段内未上报过崩溃的活跃设备占比（1 − 崩溃设备数 ÷ 活跃设备数）。绿 ≥98%，黄 ≥92%，红 <92%。",
            unit="percentunit",
            decimals=1,
            no_value="—",
            thresholds=[
                {"color": CRIT, "value": None},
                {"color": WARN, "value": 0.92},
                {"color": GOOD, "value": 0.98},
            ],
            text_sizes=kpi_sizes,
        ),
        stat(
            "登录成功率",
            (20, y, 4, 3),
            f"WITH ok AS (SELECT COALESCE(SUM(count), 0) AS n FROM counter_days WHERE event = 'auth_succeeded' AND {RANGE} AND {FILT_BASE}), "
            f"fail AS (SELECT COALESCE(SUM(count), 0) AS n FROM error_days WHERE event = 'auth_failed' AND {RANGE} AND {FILT_BASE}) "
            f"SELECT CASE WHEN ok.n + fail.n = 0 THEN NULL "
            f"ELSE LEAST(1.0, ok.n::double precision / (ok.n + fail.n)) END AS rate FROM ok, fail",
            [("rate", "登录成功率", "number")],
            desc="登录成功 ÷（登录成功 + 登录失败），排除用户中途取消，严格收敛在 [0%, 100%]。绿 ≥95%，黄 ≥85%，红 <85%。",
            unit="percentunit",
            decimals=1,
            no_value="—",
            thresholds=[
                {"color": CRIT, "value": None},
                {"color": WARN, "value": 0.85},
                {"color": GOOD, "value": 0.95},
            ],
            text_sizes=kpi_sizes,
        ),
    ]
    y += 3

    # ───────── Row 2: 活跃与用户构成 ─────────
    panels.append(row("活跃与用户构成", y))
    y += 1

    daily_active_sql = (
        f"{DAYS}, "
        f"agg AS ("
        f"SELECT day, COUNT(DISTINCT NULLIF(user_key, '')) AS users, COUNT(DISTINCT install_id) AS devices "
        f"FROM active_days WHERE day BETWEEN {FROM} AND LEAST({TO}, {TODAY}) AND {FILT_BASE} GROUP BY day"
        f") "
        f"SELECT {TS}, "
        f"CASE WHEN d.day < {TODAY} THEN COALESCE(agg.users, 0) END AS users, "
        f"CASE WHEN d.day < {TODAY} THEN COALESCE(agg.devices, 0) END AS devices, "
        f"CASE WHEN d.day = {TODAY} THEN COALESCE(agg.users, 0) END AS live_users, "
        f"CASE WHEN d.day = {TODAY} THEN COALESCE(agg.devices, 0) END AS live_devices "
        f"FROM d LEFT JOIN agg ON agg.day = d.day ORDER BY d.day"
    )
    panels.append(panel(
        "timeseries",
        "每日活跃趋势",
        (0, y, 16, 8),
        [target(
            daily_active_sql,
            [
                ("time", "时间", "timestamp_epoch"),
                ("users", "活跃用户", "number"),
                ("devices", "活跃设备", "number"),
                ("live_users", "今日实时用户", "number"),
                ("live_devices", "今日实时设备", "number"),
            ],
            "timeseries",
        )],
        "按北京时间自然日去重。已完成自然日绘为平滑实线；今日未满 24 小时单独以点标记展示，避免右端出现误导性下跌。",
        ts_defaults(smooth=True, show_points="auto", span_nulls=False),
        [
            color_override("活跃用户", C[0]),
            color_override("活跃设备", C[2]),
            live_marker_override("今日实时用户", C[0]),
            live_marker_override("今日实时设备", C[2]),
        ],
        TS_OPTS,
    ))

    plat_colors = {
        "Android": C[2],
        "iOS": C[0],
        "HarmonyOS": C[1],
        "Windows": C[4],
        "macOS": C[3],
        "Linux": C[5],
    }
    panels.append(pie(
        "平台分布",
        (16, y, 8, 8),
        f"SELECT {PLAT()} AS name, COUNT(DISTINCT install_id) AS value "
        f"FROM active_days WHERE {RANGE} AND {FILT_BASE} GROUP BY platform ORDER BY value DESC",
        "平台",
        plat_colors,
        "所选时段内各平台的去重活跃设备数占比。",
        legend_placement="right",
    ))
    y += 8

    version_sql = (
        f"SELECT app_version AS name, COUNT(DISTINCT install_id) AS value "
        f"FROM active_days WHERE {RANGE} AND {FILT_BASE} "
        f"GROUP BY app_version ORDER BY {semver_order('app_version')}"
    )
    panels.append(scroll_bar_table(
        "版本分布",
        (0, y, 8, 9),
        version_sql,
        "版本",
        "设备",
        C[0],
        136,
        "所选时段内各版本的去重活跃设备数（按 SemVer 语义版本号降序排列，可上下滚动查看全部版本）。",
    ))

    panels.append(pie(
        "渠道分布",
        (8, y, 8, 9),
        f"SELECT {CHAN()} AS name, COUNT(DISTINCT install_id) AS value "
        f"FROM active_days WHERE {RANGE} AND {FILT_BASE} GROUP BY channel ORDER BY value DESC",
        "渠道",
        {"GitHub": C[3], "App Store": C[0], "华为应用市场": C[1]},
        "所选时段内各分发渠道的去重活跃设备数占比。",
        legend_placement="bottom",
    ))

    cohort_label = (
        "CASE "
        "WHEN cohort_type = 'unknown' THEN '未知' "
        "WHEN cohort_type = 'undergrad' THEN '本科' || COALESCE(' ' || cohort_year::text, '') "
        "WHEN cohort_type = 'SY' THEN '学硕' || COALESCE(' ' || cohort_year::text, '') "
        "WHEN cohort_type = 'ZY' THEN '专硕' || COALESCE(' ' || cohort_year::text, '') "
        "WHEN cohort_type = 'BY' THEN '博士' || COALESCE(' ' || cohort_year::text, '') "
        "WHEN cohort_type = 'ZB' THEN '工程博士' || COALESCE(' ' || cohort_year::text, '') "
        "WHEN cohort_type = 'ZC' THEN '非全' || COALESCE(' ' || cohort_year::text, '') "
        "WHEN cohort_type = 'ZF' THEN '强基/专项' || COALESCE(' ' || cohort_year::text, '') "
        "WHEN cohort_type IN ('LJ', 'LB', 'LS') THEN '留学生' || COALESCE(' ' || cohort_year::text, '') "
        "ELSE cohort_type || COALESCE(' ' || cohort_year::text, '') END"
    )
    cohort_sql = (
        f"SELECT {cohort_label} AS name, COUNT(DISTINCT user_key) AS value "
        f"FROM active_days WHERE {RANGE} AND {FILT_BASE} AND user_key <> '' "
        f"GROUP BY 1 ORDER BY value DESC, name ASC"
    )
    panels.append(scroll_bar_table(
        "用户年级",
        (16, y, 8, 9),
        cohort_sql,
        "年级",
        "用户",
        C[3],
        128,
        "按学号前缀与入学年份统计的去重用户分布（按用户数降序排列，可上下滚动查看全部年级）。未识别身份归为“未知”。",
    ))
    y += 9

    # ───────── Row 3: 功能使用与健康 ─────────
    panels.append(row("功能使用与健康", y))
    y += 1

    feat_table_sql = (
        f"WITH c AS ("
        f"SELECT feature, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'feature_opened'), 0) AS opens, "
        f"COUNT(DISTINCT install_id) FILTER (WHERE event = 'feature_opened') AS devices, "
        f"CASE WHEN feature = 'health_cloud' THEN NULL "
        f"ELSE COALESCE(SUM(count) FILTER (WHERE event = 'feature_loaded' AND result <> 'failure'), 0)::double precision "
        f"/ NULLIF(SUM(count) FILTER (WHERE event = 'feature_loaded'), 0) END AS rate, "
        f"CASE WHEN feature = 'health_cloud' THEN NULL "
        f"ELSE COALESCE(SUM(count) FILTER (WHERE event = 'feature_loaded' AND result = 'partial'), 0) END AS partials, "
        f"CASE WHEN feature = 'health_cloud' THEN NULL "
        f"ELSE COALESCE(SUM(count) FILTER (WHERE event = 'feature_loaded' AND result = 'failure'), 0) END AS fails "
        f"FROM counter_days WHERE event IN ('feature_opened', 'feature_loaded') AND {RANGE} AND {FILT_FEAT} "
        f"GROUP BY feature"
        f"), "
        f"t_raw AS ("
        f"SELECT feature, SUM(count) AS tot, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'lt_250'), 0) AS b1, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'lt_500'), 0) AS b2, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'lt_1000'), 0) AS b3, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'lt_2000'), 0) AS b4, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'lt_5000'), 0) AS b5, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'lt_10000'), 0) AS b6 "
        f"FROM timing_days WHERE metric = 'feature_load' AND {RANGE} AND {FILT_FEAT} GROUP BY feature"
        f"), "
        f"t AS ("
        f"SELECT feature, {P50_EXPR} AS p50, "
        f"(b1 + b2 + b3 + b4)::double precision / NULLIF(tot, 0) AS fast FROM t_raw"
        f"), "
        f"r AS ("
        f"SELECT feature, COALESCE(SUM(count) FILTER (WHERE route = 'webvpn'), 0)::double precision "
        f"/ NULLIF(SUM(count), 0) AS vpn "
        f"FROM counter_days WHERE event = 'route_resolved' AND route <> 'none' AND {RANGE} AND {FILT_FEAT} "
        f"GROUP BY feature"
        f"), "
        f"keys AS ("
        f"SELECT feature FROM c UNION SELECT feature FROM t UNION SELECT feature FROM r"
        f") "
        f"SELECT {FEAT('k.feature')} AS name, "
        f"COALESCE(c.opens, 0) AS opens, "
        f"COALESCE(c.devices, 0) AS devices, "
        f"c.rate, "
        f"CASE WHEN k.feature = 'health_cloud' OR c.rate IS NULL THEN NULL ELSE COALESCE(c.partials, 0) END AS partials, "
        f"CASE WHEN k.feature = 'health_cloud' OR c.rate IS NULL THEN NULL ELSE COALESCE(c.fails, 0) END AS fails, "
        f"t.p50, t.fast, r.vpn "
        f"FROM keys k "
        f"LEFT JOIN c ON c.feature = k.feature "
        f"LEFT JOIN t ON t.feature = k.feature "
        f"LEFT JOIN r ON r.feature = k.feature "
        f"ORDER BY opens DESC, devices DESC, name ASC"
    )
    panels.append(panel(
        "table",
        "功能综合明细",
        (0, y, 16, 11),
        [target(
            feat_table_sql,
            [
                ("name", "功能", "string"),
                ("opens", "打开次数", "number"),
                ("devices", "使用设备", "number"),
                ("rate", "加载成功率", "number"),
                ("partials", "部分成功", "number"),
                ("fails", "失败次数", "number"),
                ("p50", "P50", "number"),
                ("fast", "2 秒内", "number"),
                ("vpn", "经 WebVPN", "number"),
            ],
        )],
        "合并主动打开、加载结果（区分部分成功 partial）、耗时分桶与线路解析的权威功能总表。加载成功率按非失败（success + empty + partial）÷ 总加载次数计算。健康云为外部跳转，不统计加载结果（显示为 —）。“经 WebVPN”分母仅含有效线路（排除 none）。",
        {
            "custom": {"align": "auto", "cellOptions": {"type": "auto"}, "inspect": False, "filterable": False},
            "decimals": 0,
            "unit": "locale",
            "noValue": "—",
        },
        [
            prop_override("功能", ("custom.align", "left"), ("custom.minWidth", 120), ("custom.filterable", True)),
            prop_override("打开次数", ("custom.width", 106)),
            prop_override("使用设备", ("custom.width", 96)),
            prop_override(
                "加载成功率",
                ("unit", "percentunit"),
                ("decimals", 1),
                ("noValue", "—"),
                ("mappings", [
                    {"type": "special", "options": {"match": "null", "result": {"text": "—", "color": "text"}}}
                ]),
                ("custom.width", 104),
                ("custom.cellOptions", {"type": "color-text"}),
                ("color", {"mode": "thresholds"}),
                ("thresholds", {
                    "mode": "absolute",
                    "steps": [
                        {"color": CRIT, "value": None},
                        {"color": WARN, "value": 0.90},
                        {"color": GOOD, "value": 0.95},
                    ],
                }),
            ),
            prop_override(
                "部分成功",
                ("noValue", "—"),
                ("custom.width", 90),
                ("custom.cellOptions", {"type": "color-text"}),
                ("color", {"mode": "thresholds"}),
                ("thresholds", {
                    "mode": "absolute",
                    "steps": [{"color": "text", "value": None}, {"color": WARN, "value": 1}],
                }),
            ),
            prop_override(
                "失败次数",
                ("noValue", "—"),
                ("custom.width", 94),
                ("custom.cellOptions", {"type": "color-text"}),
                ("color", {"mode": "thresholds"}),
                ("thresholds", {
                    "mode": "absolute",
                    "steps": [{"color": "text", "value": None}, {"color": CRIT, "value": 1}],
                }),
            ),
            prop_override("P50", ("unit", "suffix: s"), ("decimals", 1), ("noValue", "—"), ("custom.width", 74)),
            prop_override("2 秒内", ("unit", "percentunit"), ("decimals", 0), ("noValue", "—"), ("custom.width", 80)),
            prop_override("经 WebVPN", ("unit", "percentunit"), ("decimals", 0), ("noValue", "—"), ("custom.width", 96)),
        ],
        {
            "showHeader": True,
            "cellHeight": "sm",
            "footer": {"show": False},
            "sortBy": [{"displayName": "打开次数", "desc": True}],
        },
    ))

    route_sql = (
        f"WITH r AS ("
        f"SELECT CASE route WHEN 'direct' THEN '直连' WHEN 'webvpn' THEN 'WebVPN' ELSE route END AS name, "
        f"SUM(count) AS cnt FROM counter_days "
        f"WHERE event = 'route_resolved' AND route <> 'none' AND {RANGE} AND {FILT_FEAT} "
        f"GROUP BY route"
        f") "
        f"SELECT name, cnt::double precision / NULLIF(SUM(cnt) OVER (), 0) AS ratio "
        f"FROM r ORDER BY cnt DESC"
    )
    panels.append(panel(
        "bargauge",
        "访问线路",
        (16, y, 8, 5),
        [target(route_sql, [("name", "线路", "string"), ("ratio", "占比", "number")])],
        "所选时段内有效线路解析（排除 none）的直连与 WebVPN 占比。",
        {
            "unit": "percentunit",
            "decimals": 1,
            "min": 0,
            "max": 1,
            "noValue": "—",
            "color": {"mode": "fixed", "fixedColor": C[0]},
        },
        [color_override("直连", C[0]), color_override("WebVPN", C[3])],
        {
            "orientation": "horizontal",
            "displayMode": "basic",
            "valueMode": "color",
            "namePlacement": "top",
            "showUnfilled": True,
            "sizing": "auto",
            "minVizWidth": 8,
            "minVizHeight": 16,
            "reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": True},
        },
    ))

    starts_sql = (
        f"{DAYS}, "
        f"agg AS ("
        f"SELECT day, SUM(count) AS starts FROM counter_days "
        f"WHERE event = 'app_started' AND day BETWEEN {FROM} AND LEAST({TO}, {TODAY}) AND {FILT_BASE} GROUP BY day"
        f") "
        f"SELECT {TS}, "
        f"CASE WHEN d.day < {TODAY} THEN COALESCE(agg.starts, 0) END AS starts, "
        f"CASE WHEN d.day = {TODAY} THEN COALESCE(agg.starts, 0) END AS live_starts "
        f"FROM d LEFT JOIN agg ON agg.day = d.day ORDER BY d.day"
    )
    panels.append(panel(
        "timeseries",
        "每日启动趋势",
        (16, y + 5, 8, 6),
        [target(
            starts_sql,
            [
                ("time", "时间", "timestamp_epoch"),
                ("starts", "冷启动", "number"),
                ("live_starts", "今日实时", "number"),
            ],
            "timeseries",
        )],
        "每日应用冷启动次数。已完成自然日绘为实线，今日实时累计单独以点标记展示。",
        ts_defaults(smooth=True, show_points="auto", span_nulls=False),
        [color_override("冷启动", C[4]), live_marker_override("今日实时", C[4])],
        TS_OPTS,
    ))
    y += 11

    daily_opens_sql = (
        f"{DAYS}, "
        f"base AS ("
        f"SELECT day, feature, SUM(count) AS n FROM counter_days "
        f"WHERE event = 'feature_opened' AND day BETWEEN {FROM} AND LEAST({TO}, {TODAY}) AND {FILT_FEAT} "
        f"GROUP BY day, feature"
        f"), "
        f"top5 AS ("
        f"SELECT feature FROM base GROUP BY feature ORDER BY SUM(n) DESC, feature ASC LIMIT 5"
        f"), "
        f"bucketed AS ("
        f"SELECT day, CASE WHEN feature IN (SELECT feature FROM top5) THEN {FEAT('feature')} ELSE '其他' END AS metric, "
        f"SUM(n) AS n FROM base GROUP BY 1, 2"
        f"), "
        f"metrics AS ("
        f"SELECT {FEAT('feature')} AS metric, 0 AS is_other, SUM(n) AS tot "
        f"FROM base WHERE feature IN (SELECT feature FROM top5) GROUP BY feature "
        f"UNION ALL "
        f"SELECT '其他' AS metric, 1 AS is_other, SUM(n) AS tot "
        f"FROM base WHERE feature NOT IN (SELECT feature FROM top5) HAVING SUM(n) > 0"
        f") "
        f"SELECT {TS}, m.metric, COALESCE(b.n, 0) AS value "
        f"FROM d CROSS JOIN metrics m "
        f"LEFT JOIN bucketed b ON b.day = d.day AND b.metric = m.metric "
        f"ORDER BY d.day ASC, m.is_other ASC, m.tot DESC"
    )
    panels.append(panel(
        "timeseries",
        "每日功能打开",
        (0, y, 12, 8),
        [target(
            daily_opens_sql,
            [
                ("time", "时间", "timestamp_epoch"),
                ("metric", "metric", "string"),
                ("value", "value", "number"),
            ],
            "timeseries",
        )],
        "每日功能打开次数，动态选取所选时段内打开最多的前 5 项功能，其余合并为“其他”。",
        ts_defaults(draw="bars", stack=True),
        [color_override("其他", MUTED)],
        TS_OPTS,
    ))

    daily_loaded_sql = (
        f"{DAYS}, "
        f"agg AS ("
        f"SELECT day, "
        f"COALESCE(SUM(count) FILTER (WHERE result = 'success'), 0) AS ok, "
        f"COALESCE(SUM(count) FILTER (WHERE result = 'empty'), 0) AS empty, "
        f"COALESCE(SUM(count) FILTER (WHERE result = 'partial'), 0) AS partial, "
        f"COALESCE(SUM(count) FILTER (WHERE result = 'failure'), 0) AS fail "
        f"FROM counter_days WHERE event = 'feature_loaded' AND feature <> 'health_cloud' "
        f"AND day BETWEEN {FROM} AND LEAST({TO}, {TODAY}) AND {FILT_FEAT} GROUP BY day"
        f") "
        f"SELECT {TS}, COALESCE(agg.ok, 0) AS ok, COALESCE(agg.empty, 0) AS empty, "
        f"COALESCE(agg.partial, 0) AS partial, COALESCE(agg.fail, 0) AS fail "
        f"FROM d LEFT JOIN agg ON agg.day = d.day ORDER BY d.day"
    )
    panels.append(panel(
        "timeseries",
        "每日功能加载结果",
        (12, y, 12, 8),
        [target(
            daily_loaded_sql,
            [
                ("time", "时间", "timestamp_epoch"),
                ("ok", "成功", "number"),
                ("empty", "空数据", "number"),
                ("partial", "部分成功", "number"),
                ("fail", "失败", "number"),
            ],
            "timeseries",
        )],
        "每日功能加载次数，按成功、空数据（请求成功但无内容）、部分成功（partial）与失败堆叠。",
        ts_defaults(draw="bars", stack=True),
        [
            color_override("成功", C[0]),
            color_override("空数据", MUTED),
            color_override("部分成功", WARN),
            color_override("失败", CRIT),
        ],
        TS_OPTS,
    ))
    y += 8

    # ───────── Row 4: 线路与可靠性 ─────────
    panels.append(row("线路与可靠性", y))
    y += 1

    panels += [
        stat(
            "回退成功率",
            (0, y, 6, 3),
            f"SELECT COALESCE(SUM(count) FILTER (WHERE result <> 'failure'), 0)::double precision "
            f"/ NULLIF(SUM(count), 0) AS rate "
            f"FROM counter_days WHERE event = 'route_fallback' AND {RANGE} AND {FILT_FEAT}",
            [("rate", "回退成功率", "number")],
            desc="真实线路回退（route_fallback）非失败占比（success + empty + partial ÷ 总回退次数）。绿 ≥90%，黄 ≥70%，红 <70%。",
            unit="percentunit",
            decimals=1,
            no_value="—",
            thresholds=[
                {"color": CRIT, "value": None},
                {"color": WARN, "value": 0.70},
                {"color": GOOD, "value": 0.90},
            ],
            text_sizes=kpi_sizes,
        ),
        stat(
            "回退总次数",
            (6, y, 6, 3),
            f"SELECT COALESCE(SUM(count), 0) AS n "
            f"FROM counter_days WHERE event = 'route_fallback' AND {RANGE} AND {FILT_FEAT}",
            [("n", "回退次数", "number")],
            color=C[3],
            desc="所选时段内发生的真实线路回退（route_fallback）总次数。",
            no_value="0",
            text_sizes=kpi_sizes,
        ),
        stat(
            "静默认证恢复次数",
            (12, y, 6, 3),
            f"SELECT COALESCE(SUM(count), 0) AS n "
            f"FROM counter_days WHERE event = 'auth_recovered' AND result <> 'failure' AND {RANGE} AND {FILT_BASE}",
            [("n", "恢复次数", "number")],
            color=GOOD,
            desc="会话失效后静默认证自动恢复成功（auth_recovered）的真实发生次数（不受功能筛选影响；当前仅采集成功恢复事件）。",
            no_value="0",
            text_sizes=kpi_sizes,
        ),
        stat(
            "缓存读取总次数",
            (18, y, 6, 3),
            f"SELECT COALESCE(SUM(count), 0) AS n "
            f"FROM counter_days WHERE event = 'cache_read' AND {RANGE} AND {FILT_FEAT}",
            [("n", "缓存读取", "number")],
            color=C[4],
            desc="所选时段内缓存读取（cache_read）总次数，涵盖命中、未命中、过期降级与读取失败。",
            no_value="0",
            text_sizes=kpi_sizes,
        ),
    ]
    y += 3

    route_reliability_sql = (
        f"{DAYS}, "
        f"agg AS ("
        f"SELECT day, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'route_resolved' AND route = 'direct'), 0) AS direct_cnt, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'route_resolved' AND route = 'webvpn'), 0) AS vpn_cnt, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'route_fallback' AND result <> 'failure'), 0) AS fb_ok, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'route_fallback' AND result = 'failure'), 0) AS fb_fail "
        f"FROM counter_days WHERE event IN ('route_resolved', 'route_fallback') "
        f"AND day BETWEEN {FROM} AND LEAST({TO}, {TODAY}) AND {FILT_FEAT} GROUP BY day"
        f") "
        f"SELECT {TS}, "
        f"COALESCE(agg.direct_cnt, 0) AS direct_cnt, "
        f"COALESCE(agg.vpn_cnt, 0) AS vpn_cnt, "
        f"COALESCE(agg.fb_ok, 0) AS fb_ok, "
        f"COALESCE(agg.fb_fail, 0) AS fb_fail "
        f"FROM d LEFT JOIN agg ON agg.day = d.day ORDER BY d.day"
    )
    panels.append(panel(
        "timeseries",
        "直连 / WebVPN 线路与回退趋势",
        (0, y, 12, 8),
        [target(
            route_reliability_sql,
            [
                ("time", "时间", "timestamp_epoch"),
                ("direct_cnt", "直连解析", "number"),
                ("vpn_cnt", "WebVPN 解析", "number"),
                ("fb_ok", "回退成功", "number"),
                ("fb_fail", "回退失败", "number"),
            ],
            "timeseries",
        )],
        "按自然日以非堆叠折线对比有效线路解析（direct / webvpn）与真实线路回退（route_fallback）的成功/失败次数，避免将解析与回退叠加造成双重计数。",
        ts_defaults(draw="line", stack=False, fill=8, show_points="auto"),
        [
            color_override("直连解析", C[0]),
            color_override("WebVPN 解析", C[3]),
            color_override("回退成功", GOOD),
            color_override("回退失败", CRIT),
        ],
        TS_OPTS,
    ))

    cache_pie_sql = (
        f"SELECT CASE result "
        f"WHEN 'success' THEN '缓存命中' "
        f"WHEN 'empty' THEN '缓存未命中' "
        f"WHEN 'partial' THEN '过期降级' "
        f"WHEN 'failure' THEN '读取失败' "
        f"ELSE result END AS name, "
        f"SUM(count) AS value "
        f"FROM counter_days WHERE event = 'cache_read' AND {RANGE} AND {FILT_FEAT} "
        f"GROUP BY result ORDER BY value DESC"
    )
    panels.append(pie(
        "缓存命中与过期降级分布",
        (12, y, 6, 8),
        cache_pie_sql,
        "结果",
        {
            "缓存命中": GOOD,
            "缓存未命中": MUTED,
            "过期降级": WARN,
            "读取失败": CRIT,
        },
        "cache_read 四态结果分布：success（新鲜命中）、partial（过期/不完整降级）、empty（未命中）、failure（读取失败）。",
        value="次数",
        legend_placement="bottom",
    ))

    auth_recovered_sql = (
        f"{DAYS}, "
        f"agg AS ("
        f"SELECT day, COALESCE(SUM(count), 0) AS n "
        f"FROM counter_days WHERE event = 'auth_recovered' AND result <> 'failure' "
        f"AND day BETWEEN {FROM} AND LEAST({TO}, {TODAY}) AND {FILT_BASE} GROUP BY day"
        f") "
        f"SELECT {TS}, COALESCE(agg.n, 0) AS n "
        f"FROM d LEFT JOIN agg ON agg.day = d.day ORDER BY d.day"
    )
    panels.append(panel(
        "timeseries",
        "静默认证恢复趋势",
        (18, y, 6, 8),
        [target(
            auth_recovered_sql,
            [
                ("time", "时间", "timestamp_epoch"),
                ("n", "恢复次数", "number"),
            ],
            "timeseries",
        )],
        "按自然日展示静默认证自动恢复成功（auth_recovered）的真实发生次数（不受功能筛选影响；当前仅采集成功恢复事件）。",
        ts_defaults(draw="bars", stack=False),
        [color_override("恢复次数", GOOD)],
        TS_OPTS,
    ))
    y += 8

    # ───────── Row 4: 使用时段（近 30 天） ─────────
    panels.append(row("使用时段（近 30 天）", y))
    y += 1

    SPAN = f"({TO_MS} - {FROM_MS})"
    BUCKET = (
        f"CASE WHEN {SPAN} <= 21600000 THEN 60000 "
        f"WHEN {SPAN} <= 172800000 THEN 300000 "
        f"WHEN {SPAN} <= 691200000 THEN 600000 "
        f"WHEN {SPAN} <= 2764800000 THEN 3600000 "
        f"ELSE 86400000 END"
    )
    B = "(SELECT b FROM p)"
    OFF = 28800000
    MIN_FROM = "to_char(to_timestamp($__unixEpochFrom()) AT TIME ZONE 'Asia/Shanghai', 'YYYY-MM-DD\"T\"HH24:MI')"
    MIN_TO = "to_char(to_timestamp($__unixEpochTo()) AT TIME ZONE 'Asia/Shanghai', 'YYYY-MM-DD\"T\"HH24:MI')"

    def minute_sql(cols_expr, event_where, mfilt):
        return (
            f"WITH RECURSIVE p(b) AS (SELECT {BUCKET}), "
            f"k(t) AS ("
            f"SELECT (({FROM_MS} + {OFF}) / {B}) * {B} - {OFF} UNION ALL "
            f"SELECT t + {B} FROM k WHERE t + {B} <= LEAST({TO_MS}, (extract(epoch FROM now()) * 1000)::bigint)"
            f"), "
            f"m AS ("
            f"SELECT (((extract(epoch FROM (minute_at || ':00+08:00')::timestamptz) * 1000)::bigint + {OFF}) / {B}) * {B} - {OFF} AS t, "
            f"event, SUM(count) AS count "
            f"FROM minute_counts WHERE {event_where} AND minute_at BETWEEN {MIN_FROM} AND {MIN_TO} AND {mfilt} "
            f"GROUP BY 1, 2"
            f") "
            f"SELECT k.t AS time, {cols_expr} FROM k LEFT JOIN m ON m.t = k.t GROUP BY k.t ORDER BY k.t"
        )

    minute_desc = (
        "来自近 30 天匿名分钟计数（不含设备标识，不受版本筛选影响）。"
        "按所选范围自动分桶（≤6 小时按 1 分钟、≤2 天按 5 分钟、≤8 天按 10 分钟、≤32 天按 1 小时、更长按 1 天）。"
        "客户端约每 6 小时批量上传一次，最近数小时可能尚未到齐。"
    )
    panels.append(panel(
        "timeseries",
        "功能打开时段曲线",
        (0, y, 12, 8),
        [target(
            minute_sql("COALESCE(SUM(m.count), 0) AS opens", "event = 'feature_opened'", FILT_MIN_FEAT),
            [("time", "时间", "timestamp_epoch"), ("opens", "功能打开", "number")],
            "timeseries",
        )],
        minute_desc,
        ts_defaults(fill=22),
        [color_override("功能打开", C[0])],
        TS_OPTS,
    ))

    auth_cols = ", ".join(
        f"COALESCE(SUM(CASE WHEN m.event = '{e}' THEN m.count END), 0) AS {e}"
        for e in ("auth_started", "auth_succeeded", "auth_failed")
    )
    panels.append(panel(
        "timeseries",
        "登录时段曲线",
        (12, y, 12, 8),
        [target(
            minute_sql(auth_cols, "event IN ('auth_started', 'auth_succeeded', 'auth_failed')", FILT_MIN_BASE),
            [
                ("time", "时间", "timestamp_epoch"),
                ("auth_started", "发起登录", "number"),
                ("auth_succeeded", "登录成功", "number"),
                ("auth_failed", "登录失败", "number"),
            ],
            "timeseries",
        )],
        minute_desc,
        ts_defaults(fill=12),
        [color_override("发起登录", C[0]), color_override("登录成功", C[2]), color_override("登录失败", CRIT)],
        TS_OPTS,
    ))
    y += 8

    week_names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    wk = "CASE wd.w " + " ".join(f"WHEN {i} THEN '{n}'" for i, n in enumerate(week_names)) + " END"
    hcols = ", ".join(
        f"COALESCE(SUM(CASE WHEN x.h = {i} THEN x.n END)::double precision / NULLIF(MAX(dp.day_cnt), 0), 0.0) AS h{i}"
        for i in range(24)
    )
    heatmap_sql = (
        f"WITH x AS ("
        f"SELECT extract(dow FROM (left(minute_at, 10))::date)::int AS w, "
        f"left(minute_at, 10) AS d, CAST(substr(minute_at, 12, 2) AS INTEGER) AS h, count AS n "
        f"FROM minute_counts WHERE event = 'feature_opened' "
        f"AND minute_at BETWEEN {MIN_FROM} AND {MIN_TO} AND {FILT_MIN_FEAT}"
        f"), "
        f"dp AS (SELECT w, COUNT(DISTINCT d) AS day_cnt FROM x GROUP BY w), "
        f"wd(w) AS (VALUES (1),(2),(3),(4),(5),(6),(0)) "
        f"SELECT {wk} AS day, {hcols} "
        f"FROM wd LEFT JOIN x ON x.w = wd.w LEFT JOIN dp ON dp.w = wd.w "
        f"GROUP BY wd.w ORDER BY (wd.w + 6) % 7"
    )
    heatmap_overrides = [
        prop_override("星期", ("custom.cellOptions", {"type": "auto"}), ("custom.width", 56)),
    ]
    panels.append(panel(
        "table",
        "一周使用热力（日均功能打开）",
        (0, y, 24, 9),
        [target(
            heatmap_sql,
            [("day", "星期", "string")] + [(f"h{i}", f"{i:02d}", "number") for i in range(24)],
        )],
        "按星期与北京时间小时计算的日均功能打开次数（各星期独立除以该星期实际出现天数，消除 30 天内部分星期多出现 1 天造成的偏差）。",
        {
            "custom": {
                "align": "center",
                "cellOptions": {"type": "color-background", "mode": "basic"},
                "inspect": False,
                "minWidth": 46,
            },
            "unit": "locale",
            "decimals": 0,
            "min": 0,
            "noValue": "0",
            "color": {"mode": "continuous-blues"},
        },
        heatmap_overrides,
        {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}},
    ))
    y += 9

    # ───────── Row 5: 性能与耗时 ─────────
    panels.append(row("性能与耗时", y))
    y += 1

    blabel = case("bucket", BUCKETS)

    def perf_dist_sql(metrics):
        in_list = ", ".join(f"'{m}'" for m in metrics)
        return (
            f"WITH b AS ("
            f"SELECT bucket, metric, SUM(count) AS n FROM timing_days "
            f"WHERE metric IN ({in_list}) AND {RANGE} AND {FILT_BASE} "
            f"GROUP BY bucket, metric"
            f"), "
            f"tot AS (SELECT metric, SUM(n) AS s FROM b GROUP BY metric), "
            f"k(bucket) AS (VALUES " + ",".join(f"('{k}')" for k, _ in BUCKETS) + ") "
            f"SELECT {blabel} AS bucket, "
            + ", ".join(
                f"COALESCE((SELECT n::double precision / NULLIF(s, 0) FROM b JOIN tot USING(metric) "
                f"WHERE b.bucket = k.bucket AND metric = '{m}'), 0.0) AS {m}"
                for m in metrics
            )
            + f" FROM k ORDER BY {BUCKET_ORDER}"
        )

    perf_defaults = {
        "unit": "percentunit",
        "decimals": 0,
        "min": 0,
        "color": {"mode": "palette-classic"},
        "custom": {"fillOpacity": 85, "lineWidth": 0, "axisBorderShow": False},
    }
    perf_opts = {
        "orientation": "vertical",
        "stacking": "none",
        "barWidth": 0.78,
        "groupWidth": 0.76,
        "showValue": "auto",
        "xTickLabelRotation": 0,
        "legend": {"displayMode": "list", "placement": "bottom", "showLegend": True},
        "tooltip": {"mode": "multi", "sort": "none"},
    }
    panels.append(panel(
        "barchart",
        "启动、首屏与登录耗时分布",
        (0, y, 12, 9),
        [target(
            perf_dist_sql(("cold_start", "first_content", "auth")),
            [
                ("bucket", "耗时", "string"),
                ("cold_start", "冷启动", "number"),
                ("first_content", "首屏内容", "number"),
                ("auth", "登录", "number"),
            ],
        )],
        "各耗时区间在冷启动、首屏内容、登录样本中的占比（不受功能筛选影响，分布越靠左越好）。",
        perf_defaults,
        [
            color_override("冷启动", C[0]),
            color_override("首屏内容", C[2]),
            color_override("登录", C[3]),
        ],
        perf_opts,
    ))
    panels.append(panel(
        "barchart",
        "业务写入与助手耗时分布",
        (12, y, 12, 9),
        [target(
            perf_dist_sql(("write_commit", "assistant_turn")),
            [
                ("bucket", "耗时", "string"),
                ("write_commit", "写入提交", "number"),
                ("assistant_turn", "校园助手响应", "number"),
            ],
        )],
        "各耗时区间在写入提交（write_commit）与校园助手响应（assistant_turn）样本中的占比（不受功能筛选影响，分布越靠左越好）。",
        perf_defaults,
        [
            color_override("写入提交", C[1]),
            color_override("校园助手响应", C[4]),
        ],
        perf_opts,
    ))
    y += 9

    heat_sql = (
        f"WITH raw AS ("
        f"SELECT feature, SUM(count) AS tot, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'lt_250'), 0) AS b1, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'lt_500'), 0) AS b2, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'lt_1000'), 0) AS b3, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'lt_2000'), 0) AS b4, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'lt_5000'), 0) AS b5, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'lt_10000'), 0) AS b6, "
        f"COALESCE(SUM(count) FILTER (WHERE bucket = 'ge_10000'), 0) AS b7 "
        f"FROM timing_days WHERE metric = 'feature_load' AND {RANGE} AND {FILT_FEAT} GROUP BY feature"
        f") "
        f"SELECT {FEAT()} AS name, tot AS n, {P50_EXPR} AS p50, "
        f"(b1 + b2)::double precision / NULLIF(tot, 0) AS lt_500, "
        f"b3::double precision / NULLIF(tot, 0) AS lt_1000, "
        f"b4::double precision / NULLIF(tot, 0) AS lt_2000, "
        f"b5::double precision / NULLIF(tot, 0) AS lt_5000, "
        f"b6::double precision / NULLIF(tot, 0) AS lt_10000, "
        f"b7::double precision / NULLIF(tot, 0) AS ge_10000 "
        f"FROM raw ORDER BY tot DESC, name ASC"
    )
    heat_cols = [
        ("name", "功能", "string", None),
        ("n", "样本", "number", 82),
        ("p50", "P50", "number", 62),
        ("lt_500", "<0.5s", "number", 62),
        ("lt_1000", "0.5–1s", "number", 62),
        ("lt_2000", "1–2s", "number", 62),
        ("lt_5000", "2–5s", "number", 62),
        ("lt_10000", "5–10s", "number", 62),
        ("ge_10000", "≥10s", "number", 62),
    ]
    # 透明底 + 柔和蓝/琥珀透明色阶，确保深浅主题下均清晰可读。
    heat_thresholds = [
        {"color": "transparent", "value": None},
        {"color": "rgba(76, 154, 255, 0.16)", "value": 0.01},
        {"color": "rgba(76, 154, 255, 0.30)", "value": 0.15},
        {"color": "rgba(76, 154, 255, 0.46)", "value": 0.30},
        {"color": "rgba(245, 158, 11, 0.32)", "value": 0.50},
        {"color": "rgba(245, 158, 11, 0.50)", "value": 0.70},
    ]
    panels.append(panel(
        "table",
        "功能加载耗时分布",
        (0, y, 24, 9),
        [target(heat_sql, [(k, label, kind) for k, label, kind, _ in heat_cols])],
        "每行展示该功能的样本量、分段插值 P50 中位数及各耗时区间占比。",
        {
            "custom": {
                "align": "center",
                "cellOptions": {"type": "color-background", "mode": "basic"},
                "inspect": False,
                "filterable": False,
                "minWidth": 56,
            },
            "unit": "percentunit",
            "decimals": 0,
            "min": 0,
            "max": 1,
            "noValue": "—",
            "color": {"mode": "thresholds"},
            "thresholds": {"mode": "absolute", "steps": heat_thresholds},
        },
        [
            prop_override("功能", ("custom.cellOptions", {"type": "auto"}), ("custom.align", "left"), ("custom.minWidth", 104)),
            prop_override("样本", ("custom.cellOptions", {"type": "auto"}), ("unit", "locale"), ("custom.width", 82)),
            prop_override("P50", ("custom.cellOptions", {"type": "auto"}), ("unit", "suffix: s"), ("decimals", 1), ("noValue", "—"), ("custom.width", 62)),
        ] + [prop_override(label, ("custom.width", width)) for _, label, _, width in heat_cols[3:]],
        {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}},
    ))
    y += 9

    # ───────── Row 6: 稳定性 ─────────
    panels.append(row("稳定性", y))
    y += 1

    kcols = ", ".join(
        f"COALESCE(SUM(CASE WHEN e.error_kind = '{k}' THEN e.count END), 0) AS {k}" for k, _ in KIND
    )
    panels.append(panel(
        "timeseries",
        "每日错误趋势（按类型）",
        (0, y, 12, 9),
        [target(
            f"{DAYS} SELECT {TS}, {kcols} FROM d LEFT JOIN error_days e "
            f"ON e.day = d.day AND e.{FAILURES} AND {filt_feat('e.')} GROUP BY d.day ORDER BY d.day",
            [("time", "时间", "timestamp_epoch")] + [(k, v, "number") for k, v in KIND],
            "timeseries",
        )],
        "按错误类型堆叠的每日错误次数（不含界面提示 ui_error_shown，避免重复计数）。",
        ts_defaults(draw="bars", stack=True),
        [color_override(v, C[i]) for i, (_, v) in enumerate(KIND)],
        TS_OPTS,
    ))

    panels.append(panel(
        "table",
        "高频错误 Top 50",
        (12, y, 12, 9),
        [target(
            f"SELECT {EVT()} AS event, {FEAT()} AS feature, {ROUTE_DISPLAY()} AS route, "
            f"error_code, SUM(count) AS n, COUNT(DISTINCT install_id) AS devices "
            f"FROM error_days WHERE {RANGE} AND {FILT_FEAT} AND {FAILURES} "
            f"GROUP BY event, feature, route, error_code ORDER BY n DESC, devices DESC LIMIT 50",
            [
                ("event", "事件", "string"),
                ("feature", "功能", "string"),
                ("route", "线路", "string"),
                ("error_code", "错误码", "string"),
                ("n", "次数", "number"),
                ("devices", "设备", "number"),
            ],
        )],
        "所选时段内按事件、功能、线路与错误码汇总的高频错误 Top 50（不含界面提示）。详细版本归并与安全诊断样本请查看维护者诊断看板。",
        {"custom": {"align": "auto", "cellOptions": {"type": "auto"}, "inspect": True, "filterable": True},
         "decimals": 0, "unit": "locale", "noValue": "—"},
        [
            prop_override("事件", ("custom.width", 86)),
            prop_override("功能", ("custom.width", 96)),
            prop_override("线路", ("custom.width", 78), ("custom.filterable", False)),
            prop_override("错误码", ("custom.minWidth", 195)),
            prop_override("次数", ("custom.width", 84), ("custom.filterable", False)),
            prop_override("设备", ("custom.width", 74), ("custom.filterable", False)),
        ],
        {
            "showHeader": True,
            "cellHeight": "sm",
            "footer": {"show": False},
            "sortBy": [{"displayName": "次数", "desc": True}],
        },
    ))
    y += 9

    # ───────── Row 8: 长期趋势（预聚合，超 90 天留存） ─────────
    panels.append(row("长期趋势（预聚合，超 90 天留存）", y))
    y += 1

    long_daily_sql = (
        f"SELECT (extract(epoch FROM (day || 'T00:00:00+08:00')::timestamptz) * 1000)::bigint AS time, "
        f"users, devices FROM active_daily "
        f"WHERE dimension = 'all' AND {RANGE} ORDER BY day"
    )
    panels.append(panel(
        "timeseries",
        "长期每日活跃（预聚合）",
        (0, y, 12, 8),
        [target(
            long_daily_sql,
            [
                ("time", "时间", "timestamp_epoch"),
                ("users", "活跃用户", "number"),
                ("devices", "活跃设备", "number"),
            ],
            "timeseries",
        )],
        "来自 active_daily 全局预聚合表（T-1 凌晨汇总，保留超 90 天历史趋势，不受顶部筛选条件影响）。",
        ts_defaults(smooth=True, show_points="auto", span_nulls=False),
        [color_override("活跃用户", C[0]), color_override("活跃设备", C[2])],
        TS_OPTS,
    ))

    long_monthly_sql = (
        f"SELECT month, users, devices FROM active_monthly "
        f"WHERE dimension = 'all' AND month BETWEEN substr({FROM}, 1, 7) AND substr({TO}, 1, 7) "
        f"ORDER BY month"
    )
    panels.append(panel(
        "barchart",
        "月度活跃趋势（预聚合）",
        (12, y, 12, 8),
        [target(
            long_monthly_sql,
            [
                ("month", "月份", "string"),
                ("users", "月活用户", "number"),
                ("devices", "月活设备", "number"),
            ],
        )],
        "来自 active_monthly 月度预聚合表（按自然月去重，不受顶部筛选条件影响，适用于跨季度/年度长期趋势对比）。",
        {
            "unit": "locale",
            "decimals": 0,
            "min": 0,
            "color": {"mode": "palette-classic"},
            "custom": {"fillOpacity": 85, "lineWidth": 0, "axisBorderShow": False},
        },
        [color_override("月活用户", C[3]), color_override("月活设备", C[2])],
        {
            "orientation": "vertical",
            "stacking": "none",
            "barWidth": 0.72,
            "groupWidth": 0.7,
            "showValue": "auto",
            "xTickLabelRotation": 0,
            "legend": {"displayMode": "list", "placement": "bottom", "showLegend": True},
            "tooltip": {"mode": "multi", "sort": "none"},
        },
    ))
    y += 8

    long_counter_sql = (
        f"SELECT day, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'feature_opened'), 0) AS opens, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'feature_loaded' AND result <> 'failure'), 0) AS loaded_ok, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'feature_loaded' AND result = 'partial'), 0) AS loaded_partial, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'feature_loaded' AND result = 'failure'), 0) AS loaded_fail, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'route_fallback'), 0) AS route_fallbacks, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'auth_recovered'), 0) AS auth_recovered, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'cache_read'), 0) AS cache_reads "
        f"FROM counter_daily WHERE {RANGE} AND {match_vars(('app_version', 'feature'))} "
        f"GROUP BY day ORDER BY day DESC LIMIT 365"
    )
    panels.append(panel(
        "table",
        "长期事件汇总（预聚合）",
        (0, y, 12, 8),
        [target(
            long_counter_sql,
            [
                ("day", "日期", "string"),
                ("opens", "打开", "number"),
                ("loaded_ok", "加载非失败", "number"),
                ("loaded_partial", "部分成功", "number"),
                ("loaded_fail", "加载失败", "number"),
                ("route_fallbacks", "线路回退", "number"),
                ("auth_recovered", "认证恢复", "number"),
                ("cache_reads", "缓存读取", "number"),
            ],
        )],
        "来自 counter_daily 预聚合表（T-1 凌晨汇总，支持版本与功能筛选，最多显示 365 天）。",
        {"custom": {"align": "auto", "cellOptions": {"type": "auto"}, "inspect": False, "filterable": False},
         "decimals": 0, "unit": "locale", "noValue": "0"},
        [prop_override("日期", ("custom.align", "left"), ("custom.width", 104))],
        {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}},
    ))

    long_err_timing_sql = (
        f"WITH e AS ("
        f"SELECT day, "
        f"COALESCE(SUM(count) FILTER (WHERE {FAILURES}), 0) AS errors, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'crash'), 0) AS crashes "
        f"FROM error_daily WHERE {RANGE} AND {match_vars(('app_version', 'feature'))} "
        f"GROUP BY day"
        f"), "
        f"t AS ("
        f"SELECT day, "
        f"COALESCE(SUM(count) FILTER (WHERE metric = 'feature_load'), 0) AS load_samples, "
        f"COALESCE(SUM(count) FILTER (WHERE metric = 'write_commit'), 0) AS write_samples, "
        f"COALESCE(SUM(count) FILTER (WHERE metric = 'assistant_turn'), 0) AS assistant_samples "
        f"FROM timing_daily WHERE {RANGE} AND {match_vars(('app_version', 'feature'))} "
        f"GROUP BY day"
        f"), "
        f"days AS (SELECT day FROM e UNION SELECT day FROM t) "
        f"SELECT d.day, "
        f"COALESCE(e.errors, 0) AS errors, "
        f"COALESCE(e.crashes, 0) AS crashes, "
        f"COALESCE(t.load_samples, 0) AS load_samples, "
        f"COALESCE(t.write_samples, 0) AS write_samples, "
        f"COALESCE(t.assistant_samples, 0) AS assistant_samples "
        f"FROM days d LEFT JOIN e ON e.day = d.day LEFT JOIN t ON t.day = d.day "
        f"ORDER BY d.day DESC LIMIT 365"
    )
    panels.append(panel(
        "table",
        "长期错误与耗时汇总（预聚合）",
        (12, y, 12, 8),
        [target(
            long_err_timing_sql,
            [
                ("day", "日期", "string"),
                ("errors", "错误", "number"),
                ("crashes", "崩溃", "number"),
                ("load_samples", "加载样本", "number"),
                ("write_samples", "写入样本", "number"),
                ("assistant_samples", "助手样本", "number"),
            ],
        )],
        "合并 error_daily 与 timing_daily 预聚合表（T-1 凌晨汇总，支持版本与功能筛选，最多显示 365 天）。",
        {"custom": {"align": "auto", "cellOptions": {"type": "auto"}, "inspect": False, "filterable": False},
         "decimals": 0, "unit": "locale", "noValue": "0"},
        [prop_override("日期", ("custom.align", "left"), ("custom.width", 104))],
        {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}},
    ))
    y += 8

    # ───────── Row 9: 数据管道与口径（默认折叠） ─────────
    py_ = y + 1
    pipe_sql = (
        "SELECT metric, value FROM (VALUES "
        f"(1, '今日接收批次', (SELECT COUNT(*)::text FROM batches WHERE to_char(received_at::timestamptz AT TIME ZONE 'Asia/Shanghai', 'YYYY-MM-DD') = {TODAY})), "
        "(2, '近 7 天接收批次', (SELECT COUNT(*)::text FROM batches WHERE received_at::timestamptz >= now() - INTERVAL '7 days')), "
        "(3, '汇总任务最后成功日', COALESCE((SELECT last_success_day FROM job_state WHERE job = 'aggregate'), '尚未运行')), "
        "(4, '近 30 天主动删除设备', (SELECT COUNT(*)::text FROM erased_installs WHERE erased_at::timestamptz >= now() - INTERVAL '30 days')), "
        "(5, '活跃明细最早日期', COALESCE((SELECT MIN(day) FROM active_days), '—')), "
        "(6, '最近批次接收时间（北京）', COALESCE((SELECT to_char(MAX(received_at)::timestamptz AT TIME ZONE 'Asia/Shanghai', 'YYYY-MM-DD HH24:MI:SS') FROM batches), '—'))"
        ") AS t(ord, metric, value) ORDER BY ord"
    )
    pipe = [
        panel(
            "table",
            "数据管道状态",
            (0, py_, 12, 8),
            [target(pipe_sql, [("metric", "指标", "string"), ("value", "状态", "string")])],
            "服务端整体接收与定时汇总状态（不受顶部筛选条件影响）。定时汇总任务每天北京时间 03:00 运行。",
            {"custom": {"align": "left", "cellOptions": {"type": "auto"}, "inspect": False}},
            [prop_override("指标", ("custom.width", 210))],
            {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}},
        ),
        panel(
            "text",
            "统计口径说明",
            (12, py_, 12, 8),
            [],
            "",
            options={
                "mode": "markdown",
                "content": (
                    "- **时区与完整日口径**：所有日期与时段均按**北京时间（Asia/Shanghai）**自然日划分。"
                    "「每日活跃趋势」与「每日启动趋势」将已完成自然日绘为实线，今日实时累计单独标记，避免盘中未满 24 小时造成下跌误判。\n"
                    "- **上报周期与迟到修订**：客户端约每 **6 小时**批量上传一次，冷启动首次上报通常尚未绑定账号，因此当天及近数小时数据存在滞后；"
                    "7 天内的迟到批次仍可能小幅修订近期统计。\n"
                    "- **保留周期与预聚合表**：活跃明细保留 13 个月，功能/耗时/错误明细保留 90 天，匿名分钟计数（`minute_counts`）保留 30 天。"
                    "「长期趋势（预聚合，超 90 天留存）」面板直接读取每日 03:00 汇总的 `active_daily`、`active_monthly`、`counter_daily`、`error_daily`、`timing_daily` 五张长期预聚合表。\n"
                    "- **加载结果与 partial 口径**：加载成功率按非失败（`success` + `empty` + `partial`）÷ 总加载次数计算；"
                    "「功能综合明细」与「每日功能加载结果」独立拆出**部分成功（`partial`）**以便区分降级可用与完全成功。\n"
                    "- **线路、可靠性与新耗时**：新增 `route_fallback`（真实线路回退成功率）、`auth_recovered`（静默认证恢复成功次数）、"
                    "`cache_read`（缓存新鲜命中 / 过期或不完整降级 / 未命中 / 读取失败）以及 `write_commit`（写入提交）与 `assistant_turn`（校园助手响应）耗时分布。\n"
                    "- **用户与设备口径**：活跃用户按账号派生哈希去重，未登录设备仅计入活跃设备；活跃设备按安装标识去重，重装会产生新标识。\n"
                    "- **删除数据范围**：用户主动删除已上传数据后，与安装标识关联的活跃、计数、耗时、错误与样本明细会立即删除；"
                    "**近 30 天匿名分钟计数（`minute_counts`）不含任何设备或用户标识，为不可逆聚合计数，无法按设备回溯删除**。\n"
                    "- **隐私与维护者看板**：本看板使用只读聚合数据源 `ubaa-postgres`，不查询 `error_samples`，不暴露安装或用户标识。"
                    "版本归并、崩溃定位与安全诊断样本仅在独立的**「UBAA 错误诊断（维护者）」**看板（`ubaa-diagnostics`）中提供。"
                ),
            },
        ),
    ]
    panels.append(row("数据管道与口径", y, collapsed=True, panels=pipe))

    return {
        "uid": "ubaa-telemetry",
        "title": "UBAA 使用情况",
        "tags": ["ubaa", "telemetry"],
        "timezone": "Asia/Shanghai",
        "editable": True,
        "graphTooltip": 1,
        "fiscalYearStartMonth": 0,
        "liveNow": False,
        "refresh": "15m",
        "schemaVersion": 41,
        "version": 1,
        "time": {"from": "now-30d/d", "to": "now"},
        "timepicker": {"refresh_intervals": ["5m", "15m", "1h", "6h"]},
        "annotations": {"list": []},
        "links": [],
        "templating": {
            "list": [
                custom_var("platform", "平台", PLATFORMS),
                custom_var("channel", "渠道", CHANNELS),
                query_var(
                    "app_version",
                    "版本",
                    f"SELECT v AS __text, v AS __value "
                    f"FROM (SELECT DISTINCT app_version AS v FROM active_days WHERE {RANGE}) s "
                    f"ORDER BY {semver_order('v')}",
                    DS,
                ),
                custom_var("feature", "功能", FEATURES),
            ]
        },
        "panels": panels,
    }


def build_maintenance():
    """生成仅供已授权维护者使用的错误诊断看板（uid: ubaa-error-diagnostics，数据源: ubaa-diagnostics）。"""
    _id[0] = 0
    panels = []
    y = 0

    def d_event(alias=""):
        sel = "${event:sqlstring}"
        return f"(('__all' IN ({sel}) AND {alias}event <> 'ui_error_shown') OR {alias}event IN ({sel}))"

    d_dev = lambda alias="": match_vars(("app_version", "platform", "channel"), alias)
    d_write = lambda alias="": match_vars(("app_version", "platform", "channel", "feature", "route"), alias)
    d_err = lambda alias="": " AND ".join([
        match_vars(("app_version", "platform", "channel"), alias),
        d_event(alias),
        match_vars(("feature", "route", "error_kind", "error_code"), alias),
    ])
    d_ui_err = lambda alias="": match_vars(
        ("app_version", "platform", "channel", "feature", "route", "error_kind", "error_code"), alias
    )
    d_crash = lambda alias="": match_vars(
        ("app_version", "platform", "channel", "feature", "route", "error_kind", "error_code"), alias
    )

    D_DEV = d_dev()
    D_WRITE = d_write()
    D_ERR = d_err()
    D_UI_ERR = d_ui_err()
    D_CRASH = d_crash()

    variables = [
        query_var(
            "app_version",
            "版本",
            f"SELECT v AS __text, v AS __value FROM ("
            f"SELECT app_version AS v FROM counter_days WHERE {RANGE} "
            f"UNION SELECT app_version AS v FROM error_days WHERE {RANGE}"
            f") s ORDER BY {semver_order('v')}",
            DIAGNOSTICS_DS,
        ),
        custom_var("platform", "平台", PLATFORMS),
        custom_var("channel", "渠道", CHANNELS),
        custom_var("event", "事件", ALL_ERROR_EVENTS),
        query_var(
            "feature",
            "功能",
            f"SELECT {FEAT('f')} AS __text, f AS __value FROM ("
            f"SELECT feature AS f FROM counter_days WHERE {RANGE} "
            f"UNION SELECT feature AS f FROM error_days WHERE {RANGE}"
            f") s ORDER BY __text",
            DIAGNOSTICS_DS,
        ),
        custom_var("route", "线路", ROUTES),
        custom_var("error_kind", "类型", KIND),
        query_var(
            "error_code",
            "错误码",
            f"SELECT DISTINCT error_code AS __text, error_code AS __value "
            f"FROM error_days WHERE {RANGE} ORDER BY __text",
            DIAGNOSTICS_DS,
        ),
    ]

    # ───────── Row 1: 诊断概览 ─────────
    panels.append(row("诊断概览", y))
    y += 1

    diag_kpi_sizes = {"valueSize": 26}
    panels += [
        stat(
            "错误总数",
            (0, y, 4, 3),
            f"SELECT COALESCE(SUM(count), 0) AS n FROM error_days WHERE {RANGE} AND {D_ERR}",
            [("n", "错误总数", "number")],
            color=C[1],
            desc="当前筛选条件下的错误计数总和（事件为 All 时默认不含界面提示，可在顶部单独勾选查看）。",
            no_value="0",
            ds=DIAGNOSTICS_DS,
            text_sizes=diag_kpi_sizes,
        ),
        stat(
            "受影响设备",
            (4, y, 4, 3),
            f"SELECT COUNT(DISTINCT install_id) AS n FROM error_days WHERE {RANGE} AND {D_ERR}",
            [("n", "受影响设备", "number")],
            color=C[1],
            desc="当前筛选条件下至少上报过一次错误的去重设备数。",
            no_value="0",
            ds=DIAGNOSTICS_DS,
            text_sizes=diag_kpi_sizes,
        ),
        stat(
            "设备故障率",
            (8, y, 4, 3),
            f"WITH a AS (SELECT COUNT(DISTINCT install_id) AS n FROM active_days WHERE {RANGE} AND {D_DEV}), "
            f"e AS (SELECT COUNT(DISTINCT install_id) AS n FROM error_days WHERE {RANGE} AND {D_ERR}) "
            f"SELECT CASE WHEN a.n = 0 THEN NULL ELSE LEAST(1.0, e.n::double precision / a.n) END AS rate FROM a, e",
            [("rate", "设备故障率", "number")],
            desc="筛选后的受影响设备数 ÷ 所选版本/平台/渠道的活跃设备数。绿 <5%，黄 <15%，红 ≥15%。",
            unit="percentunit",
            decimals=1,
            no_value="—",
            thresholds=[
                {"color": GOOD, "value": None},
                {"color": WARN, "value": 0.05},
                {"color": CRIT, "value": 0.15},
            ],
            ds=DIAGNOSTICS_DS,
            text_sizes=diag_kpi_sizes,
        ),
        stat(
            "写入成功率",
            (12, y, 4, 3),
            f"SELECT COALESCE(SUM(count) FILTER (WHERE result = 'success'), 0)::double precision "
            f"/ NULLIF(SUM(count), 0) AS rate "
            f"FROM counter_days WHERE event = 'write_completed' AND {RANGE} AND {D_WRITE}",
            [("rate", "写入成功率", "number")],
            desc="写操作（write_completed）成功占比，按版本/平台/渠道/功能/线路筛选，不受错误码影响。绿 ≥97%，黄 ≥90%，红 <90%。",
            unit="percentunit",
            decimals=1,
            no_value="—",
            thresholds=[
                {"color": CRIT, "value": None},
                {"color": WARN, "value": 0.90},
                {"color": GOOD, "value": 0.97},
            ],
            ds=DIAGNOSTICS_DS,
            text_sizes=diag_kpi_sizes,
        ),
        stat(
            "用户可见报错",
            (16, y, 4, 3),
            f"SELECT COALESCE(SUM(count), 0) AS n FROM error_days WHERE event = 'ui_error_shown' AND {RANGE} AND {D_UI_ERR}",
            [("n", "用户可见报错", "number")],
            color=WARN,
            desc="真实向用户界面展示的报错曝光次数（ui_error_shown），不受顶部事件筛选排除影响，用于区分底层失败与用户感知。",
            no_value="0",
            ds=DIAGNOSTICS_DS,
            text_sizes=diag_kpi_sizes,
        ),
        stat(
            "诊断样本数",
            (20, y, 4, 3),
            f"SELECT COUNT(*) AS n FROM error_samples WHERE {RANGE} AND {D_ERR}",
            [("n", "诊断样本数", "number")],
            color=C[0],
            desc="当前筛选条件命中的安全诊断样本记录条数（保留 14 天）。",
            no_value="0",
            ds=DIAGNOSTICS_DS,
            text_sizes=diag_kpi_sizes,
        ),
    ]
    y += 3

    # ───────── Row 2: 趋势与版本健康对比 ─────────
    panels.append(row("趋势与版本健康对比", y))
    y += 1

    kcols = ", ".join(
        f"COALESCE(SUM(CASE WHEN e.error_kind = '{k}' THEN e.count END), 0) AS {k}" for k, _ in KIND
    )
    panels.append(panel(
        "timeseries",
        "每日错误趋势（按类型）",
        (0, y, 10, 8),
        [target(
            f"{DAYS} SELECT {TS}, {kcols} FROM d LEFT JOIN error_days e "
            f"ON e.day = d.day AND {d_err('e.')} GROUP BY d.day ORDER BY d.day",
            [("time", "时间", "timestamp_epoch")] + [(k, v, "number") for k, v in KIND],
            "timeseries",
            ds=DIAGNOSTICS_DS,
        )],
        "当前筛选条件下按错误类型堆叠的每日错误次数。",
        ts_defaults(draw="bars", stack=True),
        [color_override(v, C[i]) for i, (_, v) in enumerate(KIND)],
        TS_OPTS,
        ds=DIAGNOSTICS_DS,
    ))

    ver_health_sql = (
        f"WITH a AS ("
        f"SELECT app_version, COUNT(DISTINCT install_id) AS active_devices "
        f"FROM active_days WHERE {RANGE} AND {D_DEV} GROUP BY app_version"
        f"), "
        f"e AS ("
        f"SELECT app_version, SUM(count) AS error_count, COUNT(DISTINCT install_id) AS error_devices "
        f"FROM error_days WHERE {RANGE} AND {D_ERR} GROUP BY app_version"
        f"), "
        f"c AS ("
        f"SELECT app_version, SUM(count) AS crash_count, COUNT(DISTINCT install_id) AS crash_devices "
        f"FROM error_days WHERE event = 'crash' AND {RANGE} AND {D_DEV} GROUP BY app_version"
        f"), "
        f"vers AS ("
        f"SELECT app_version FROM a UNION SELECT app_version FROM e UNION SELECT app_version FROM c"
        f") "
        f"SELECT v.app_version, "
        f"COALESCE(a.active_devices, 0) AS active_devices, "
        f"COALESCE(e.error_count, 0) AS error_count, "
        f"COALESCE(e.error_devices, 0) AS error_devices, "
        f"CASE WHEN COALESCE(a.active_devices, 0) = 0 THEN NULL "
        f"ELSE LEAST(1.0, COALESCE(e.error_devices, 0)::double precision / a.active_devices) END AS error_rate, "
        f"COALESCE(c.crash_count, 0) AS crash_count, "
        f"CASE WHEN COALESCE(a.active_devices, 0) = 0 THEN NULL "
        f"ELSE GREATEST(0.0, LEAST(1.0, 1.0 - COALESCE(c.crash_devices, 0)::double precision / a.active_devices)) END AS crash_free_rate "
        f"FROM vers v "
        f"LEFT JOIN a ON a.app_version = v.app_version "
        f"LEFT JOIN e ON e.app_version = v.app_version "
        f"LEFT JOIN c ON c.app_version = v.app_version "
        f"ORDER BY {semver_order('v.app_version')}"
    )
    panels.append(panel(
        "table",
        "各版本健康度对比",
        (10, y, 14, 8),
        [target(
            ver_health_sql,
            [
                ("app_version", "版本", "string"),
                ("active_devices", "活跃设备", "number"),
                ("error_count", "错误次数", "number"),
                ("error_devices", "受影响设备", "number"),
                ("error_rate", "设备错误率", "number"),
                ("crash_count", "崩溃次数", "number"),
                ("crash_free_rate", "无崩溃率", "number"),
            ],
            ds=DIAGNOSTICS_DS,
        )],
        "按 SemVer 降序对比各版本的活跃规模、错误率与无崩溃率，用于快速判断新版本回归。",
        {"custom": {"align": "auto", "cellOptions": {"type": "auto"}, "inspect": False, "filterable": False},
         "decimals": 0, "unit": "locale", "noValue": "—"},
        [
            prop_override("版本", ("custom.align", "left"), ("custom.minWidth", 118), ("custom.filterable", True)),
            prop_override("活跃设备", ("custom.width", 92)),
            prop_override("错误次数", ("custom.width", 92)),
            prop_override("受影响设备", ("custom.width", 106)),
            prop_override(
                "设备错误率",
                ("unit", "percentunit"),
                ("decimals", 1),
                ("noValue", "—"),
                ("custom.width", 102),
                ("custom.cellOptions", {"type": "color-text"}),
                ("color", {"mode": "thresholds"}),
                ("thresholds", {
                    "mode": "absolute",
                    "steps": [
                        {"color": GOOD, "value": None},
                        {"color": WARN, "value": 0.05},
                        {"color": CRIT, "value": 0.15},
                    ],
                }),
            ),
            prop_override(
                "崩溃次数",
                ("custom.width", 92),
                ("custom.cellOptions", {"type": "color-text"}),
                ("color", {"mode": "thresholds"}),
                ("thresholds", {
                    "mode": "absolute",
                    "steps": [{"color": "text", "value": None}, {"color": CRIT, "value": 1}],
                }),
            ),
            prop_override(
                "无崩溃率",
                ("unit", "percentunit"),
                ("decimals", 1),
                ("noValue", "—"),
                ("custom.width", 92),
                ("custom.cellOptions", {"type": "color-text"}),
                ("color", {"mode": "thresholds"}),
                ("thresholds", {
                    "mode": "absolute",
                    "steps": [
                        {"color": CRIT, "value": None},
                        {"color": WARN, "value": 0.97},
                        {"color": GOOD, "value": 0.99},
                    ],
                }),
            ),
        ],
        {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}},
        ds=DIAGNOSTICS_DS,
    ))
    y += 8

    ui_compare_sql = (
        f"{DAYS}, "
        f"agg AS ("
        f"SELECT day, "
        f"COALESCE(SUM(count) FILTER (WHERE {FAILURES}), 0) AS backend_fails, "
        f"COALESCE(SUM(count) FILTER (WHERE event = 'ui_error_shown'), 0) AS ui_shown "
        f"FROM error_days WHERE day BETWEEN {FROM} AND LEAST({TO}, {TODAY}) AND {D_UI_ERR} GROUP BY day"
        f") "
        f"SELECT {TS}, COALESCE(agg.backend_fails, 0) AS backend_fails, COALESCE(agg.ui_shown, 0) AS ui_shown "
        f"FROM d LEFT JOIN agg ON agg.day = d.day ORDER BY d.day"
    )
    panels.append(panel(
        "timeseries",
        "底层失败与用户可见报错对比",
        (0, y, 12, 8),
        [target(
            ui_compare_sql,
            [
                ("time", "时间", "timestamp_epoch"),
                ("backend_fails", "底层失败", "number"),
                ("ui_shown", "用户可见报错", "number"),
            ],
            "timeseries",
            ds=DIAGNOSTICS_DS,
        )],
        "对比底层失败（功能/写入/登录失败与崩溃）与用户可见报错（ui_error_shown），不受顶部事件筛选排除影响，便于评估真实用户感知影响面。",
        ts_defaults(draw="line", stack=False, fill=12),
        [color_override("底层失败", C[0]), color_override("用户可见报错", WARN)],
        TS_OPTS,
        ds=DIAGNOSTICS_DS,
    ))

    ui_top_sql = (
        f"SELECT app_version, {FEAT()} AS feature, {ROUTE_DISPLAY()} AS route, "
        f"{case('error_kind', KIND)} AS kind, error_code, "
        f"SUM(count) AS n, COUNT(DISTINCT install_id) AS devices, MAX(day) AS last_day "
        f"FROM error_days WHERE event = 'ui_error_shown' AND {RANGE} AND {D_UI_ERR} "
        f"GROUP BY app_version, feature, route, error_kind, error_code "
        f"ORDER BY n DESC, devices DESC, last_day DESC LIMIT 50"
    )
    panels.append(panel(
        "table",
        "用户可见报错高频排行",
        (12, y, 12, 8),
        [target(
            ui_top_sql,
            [
                ("app_version", "版本", "string"),
                ("feature", "功能", "string"),
                ("route", "线路", "string"),
                ("kind", "类型", "string"),
                ("error_code", "错误码", "string"),
                ("n", "曝光次数", "number"),
                ("devices", "设备", "number"),
                ("last_day", "最近日期", "string"),
            ],
            ds=DIAGNOSTICS_DS,
        )],
        "汇总向用户界面实际展示的高频报错（ui_error_shown），不受顶部事件筛选排除影响（最多 50 行）。",
        {"custom": {"align": "auto", "cellOptions": {"type": "auto"}, "inspect": True, "filterable": True},
         "decimals": 0, "unit": "locale", "noValue": "—"},
        [
            prop_override("版本", ("custom.width", 104)),
            prop_override("功能", ("custom.width", 96)),
            prop_override("线路", ("custom.width", 74), ("custom.filterable", False)),
            prop_override("类型", ("custom.width", 68)),
            prop_override("错误码", ("custom.minWidth", 180)),
            prop_override("曝光次数", ("custom.width", 88), ("custom.filterable", False)),
            prop_override("设备", ("custom.width", 70), ("custom.filterable", False)),
            prop_override("最近日期", ("custom.width", 100), ("custom.filterable", False)),
        ],
        {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}},
        ds=DIAGNOSTICS_DS,
    ))
    y += 8

    # ───────── Row 3: 崩溃与 Panic 排行 ─────────
    panels.append(row("崩溃与 Panic 排行", y))
    y += 1

    crash_file_expr = short_source("regexp_replace(source, ':[0-9]+$', '')")
    crash_top_expr = short_source("(ARRAY_AGG(source ORDER BY count DESC, day DESC))[1]")
    crash_sql = (
        f"SELECT app_version, {PLAT()} AS platform, error_code, "
        f"COALESCE(NULLIF({crash_file_expr}, ''), '—') AS source_file, "
        f"COALESCE(NULLIF({crash_top_expr}, ''), '—') AS top_source, "
        f"SUM(count) AS n, COUNT(DISTINCT install_id) AS devices, MAX(day) AS last_day "
        f"FROM error_days WHERE event = 'crash' AND {RANGE} AND {D_CRASH} "
        f"GROUP BY app_version, platform, error_code, regexp_replace(source, ':[0-9]+$', '') "
        f"ORDER BY n DESC, devices DESC, last_day DESC LIMIT 100"
    )
    panels.append(panel(
        "table",
        "崩溃与 Panic 排行（按文件归并）",
        (0, y, 24, 9),
        [target(
            crash_sql,
            [
                ("app_version", "版本", "string"),
                ("platform", "平台", "string"),
                ("error_code", "异常码", "string"),
                ("source_file", "归并文件", "string"),
                ("top_source", "代表位置", "string"),
                ("n", "次数", "number"),
                ("devices", "设备", "number"),
                ("last_day", "最近日期", "string"),
            ],
            ds=DIAGNOSTICS_DS,
        )],
        "仅统计 event='crash'，去除行号按源码文件归并，同时保留最高频的具体报错行号作为代表位置（已精简公共路径前缀，点击单元格可查看完整文本）。",
        {"custom": {"align": "auto", "cellOptions": {"type": "auto"}, "inspect": True, "filterable": True},
         "decimals": 0, "unit": "locale", "noValue": "—"},
        [
            prop_override("版本", ("custom.width", 108)),
            prop_override("平台", ("custom.width", 82)),
            prop_override("异常码", ("custom.width", 170)),
            prop_override("归并文件", ("custom.minWidth", 240)),
            prop_override("代表位置", ("custom.minWidth", 270)),
            prop_override("次数", ("custom.width", 82), ("custom.filterable", False)),
            prop_override("设备", ("custom.width", 72), ("custom.filterable", False)),
            prop_override("最近日期", ("custom.width", 106), ("custom.filterable", False)),
        ],
        {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}},
        ds=DIAGNOSTICS_DS,
    ))
    y += 9

    # ───────── Row 4: 错误明细 ─────────
    panels.append(row("错误明细", y))
    y += 1

    err_detail_sql = (
        f"SELECT app_version, {PLAT()} AS platform, {ALL_EVT()} AS event, {FEAT()} AS feature, "
        f"{ROUTE_DISPLAY()} AS route, {case('error_kind', KIND)} AS kind, error_code, "
        f"CASE WHEN retryable = 1 THEN '是' ELSE '否' END AS retry, "
        f"COALESCE(NULLIF({short_source('(ARRAY_AGG(source ORDER BY count DESC, day DESC))[1]')}, ''), '—') AS top_source, "
        f"SUM(count) AS n, COUNT(DISTINCT install_id) AS devices, "
        f"MAX(day) AS last_day "
        f"FROM error_days WHERE {RANGE} AND {D_ERR} "
        f"GROUP BY app_version, platform, event, feature, route, error_kind, error_code, retryable, "
        f"regexp_replace(source, ':[0-9]+$', '') "
        f"ORDER BY n DESC, devices DESC, last_day DESC LIMIT 200"
    )
    panels.append(panel(
        "table",
        "错误明细（聚合归并）",
        (0, y, 24, 10),
        [target(
            err_detail_sql,
            [
                ("app_version", "版本", "string"),
                ("platform", "平台", "string"),
                ("event", "事件", "string"),
                ("feature", "功能", "string"),
                ("route", "线路", "string"),
                ("kind", "类型", "string"),
                ("error_code", "错误码", "string"),
                ("retry", "可重试", "string"),
                ("top_source", "代表位置", "string"),
                ("n", "次数", "number"),
                ("devices", "设备", "number"),
                ("last_day", "最近日期", "string"),
            ],
            ds=DIAGNOSTICS_DS,
        )],
        "按版本、平台、事件、功能、线路、错误类型、错误码、可重试标记与去行号后的报错文件聚合归并，展示最高频代表位置（最多 200 行）。",
        {"custom": {"align": "auto", "cellOptions": {"type": "auto"}, "inspect": True, "filterable": True},
         "decimals": 0, "unit": "locale", "noValue": "—"},
        [
            prop_override("版本", ("custom.width", 106)),
            prop_override("平台", ("custom.width", 80)),
            prop_override("事件", ("custom.width", 88)),
            prop_override("功能", ("custom.width", 94)),
            prop_override("线路", ("custom.width", 74), ("custom.filterable", False)),
            prop_override("类型", ("custom.width", 68)),
            prop_override("错误码", ("custom.width", 196)),
            prop_override("可重试", ("custom.width", 66), ("custom.filterable", False)),
            prop_override("代表位置", ("custom.minWidth", 240)),
            prop_override("次数", ("custom.width", 86), ("custom.filterable", False)),
            prop_override("设备", ("custom.width", 72), ("custom.filterable", False)),
            prop_override("最近日期", ("custom.width", 102), ("custom.filterable", False)),
        ],
        {
            "showHeader": True,
            "cellHeight": "sm",
            "footer": {"show": False},
            "sortBy": [{"displayName": "次数", "desc": True}],
        },
        ds=DIAGNOSTICS_DS,
    ))
    y += 10

    # ───────── Row 5: 写入排查 ─────────
    panels.append(row("写入排查", y))
    y += 1

    daily_write_sql = (
        f"{DAYS}, "
        f"agg AS ("
        f"SELECT day, "
        f"COALESCE(SUM(count) FILTER (WHERE result = 'success'), 0) AS ok, "
        f"COALESCE(SUM(count) FILTER (WHERE result = 'failure'), 0) AS fail "
        f"FROM counter_days WHERE event = 'write_completed' "
        f"AND day BETWEEN {FROM} AND LEAST({TO}, {TODAY}) AND {D_WRITE} GROUP BY day"
        f") "
        f"SELECT {TS}, COALESCE(agg.ok, 0) AS ok, COALESCE(agg.fail, 0) AS fail "
        f"FROM d LEFT JOIN agg ON agg.day = d.day ORDER BY d.day"
    )
    panels.append(panel(
        "timeseries",
        "每日写入结果趋势",
        (0, y, 10, 8),
        [target(
            daily_write_sql,
            [
                ("time", "时间", "timestamp_epoch"),
                ("ok", "成功", "number"),
                ("fail", "失败", "number"),
            ],
            "timeseries",
            ds=DIAGNOSTICS_DS,
        )],
        "按自然日堆叠展示写操作（write_completed）成功与失败次数，不受错误码与事件筛选影响。",
        ts_defaults(draw="bars", stack=True),
        [color_override("成功", GOOD), color_override("失败", CRIT)],
        TS_OPTS,
        ds=DIAGNOSTICS_DS,
    ))

    write_sql = (
        f"SELECT app_version, {FEAT()} AS feature, {ROUTE_DISPLAY()} AS route, "
        f"COALESCE(SUM(count) FILTER (WHERE result = 'success'), 0) AS ok, "
        f"COALESCE(SUM(count) FILTER (WHERE result = 'failure'), 0) AS fail, "
        f"COALESCE(SUM(count) FILTER (WHERE result = 'success'), 0)::double precision / NULLIF(SUM(count), 0) AS rate, "
        f"COUNT(DISTINCT install_id) AS devices "
        f"FROM counter_days WHERE event = 'write_completed' AND {RANGE} AND {D_WRITE} "
        f"GROUP BY app_version, feature, route ORDER BY COALESCE(SUM(count), 0) DESC, fail DESC LIMIT 100"
    )
    panels.append(panel(
        "table",
        "功能写入结果与成功率",
        (10, y, 14, 8),
        [target(
            write_sql,
            [
                ("app_version", "版本", "string"),
                ("feature", "功能", "string"),
                ("route", "线路", "string"),
                ("ok", "成功", "number"),
                ("fail", "失败", "number"),
                ("rate", "成功率", "number"),
                ("devices", "设备", "number"),
            ],
            ds=DIAGNOSTICS_DS,
        )],
        "统计 write_completed 写操作成功与失败次数（含资格校验失败）；错误码与事件筛选不影响本表分母。",
        {"custom": {"align": "auto", "cellOptions": {"type": "auto"}, "inspect": False, "filterable": True},
         "decimals": 0, "unit": "locale", "noValue": "—"},
        [
            prop_override("版本", ("custom.minWidth", 118)),
            prop_override("功能", ("custom.width", 110)),
            prop_override("线路", ("custom.width", 88)),
            prop_override("成功", ("custom.width", 84), ("custom.filterable", False)),
            prop_override(
                "失败",
                ("custom.width", 84),
                ("custom.filterable", False),
                ("custom.cellOptions", {"type": "color-text"}),
                ("color", {"mode": "thresholds"}),
                ("thresholds", {
                    "mode": "absolute",
                    "steps": [{"color": "text", "value": None}, {"color": CRIT, "value": 1}],
                }),
            ),
            prop_override(
                "成功率",
                ("unit", "percentunit"),
                ("decimals", 1),
                ("noValue", "—"),
                ("custom.width", 92),
                ("custom.filterable", False),
                ("custom.cellOptions", {"type": "color-text"}),
                ("color", {"mode": "thresholds"}),
                ("thresholds", {
                    "mode": "absolute",
                    "steps": [
                        {"color": CRIT, "value": None},
                        {"color": WARN, "value": 0.90},
                        {"color": GOOD, "value": 0.97},
                    ],
                }),
            ),
            prop_override("设备", ("custom.width", 76), ("custom.filterable", False)),
        ],
        {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}},
        ds=DIAGNOSTICS_DS,
    ))
    y += 8

    # ───────── Row 6: 诊断样本 ─────────
    panels.append(row("诊断样本", y))
    y += 1

    sample_source_expr = short_source("COALESCE(diagnostic->>'source', NULLIF(source, ''))")
    samples_sql = (
        f"SELECT day, app_version, "
        f"CASE WHEN platform = '' THEN '—' ELSE {PLAT()} END AS platform, "
        f"{ALL_EVT()} AS event, {FEAT()} AS feature, {ROUTE_DISPLAY()} AS route, error_code, "
        f"SUM(sample_count) AS n, COUNT(DISTINCT install_id) AS devices, "
        f"{sample_source_expr} AS source, "
        f"diagnostic->>'stage' AS stage, "
        f"diagnostic->>'reason' AS reason, "
        f"diagnostic->>'status' AS status, "
        f"diagnostic->>'upstream_message' AS upstream_message, "
        f"diagnostic->>'upstream_code' AS upstream_code, "
        f"diagnostic->>'response_kind' AS response_kind, "
        f"NULLIF(diagnostic->>'response_bytes', '')::bigint AS response_bytes, "
        f"CASE WHEN diagnostic->>'json_line' IS NOT NULL OR diagnostic->>'json_column' IS NOT NULL "
        f"THEN COALESCE(diagnostic->>'json_line', '?') || ':' || COALESCE(diagnostic->>'json_column', '?') END AS json_pos, "
        f"(diagnostic->'json_types')::text AS json_types, "
        f"NULLIF(MAX(updated_at), '') AS updated_at "
        f"FROM error_samples WHERE {RANGE} AND {D_ERR} "
        f"GROUP BY 1, 2, 3, 4, 5, 6, 7, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19 "
        f"ORDER BY day DESC, n DESC, devices DESC LIMIT 200"
    )
    panels.append(panel(
        "table",
        "安全诊断样本（全部 11 项字段）",
        (0, y, 24, 12),
        [target(
            samples_sql,
            [
                ("day", "日期", "string"),
                ("app_version", "版本", "string"),
                ("platform", "平台", "string"),
                ("event", "事件", "string"),
                ("feature", "功能", "string"),
                ("route", "线路", "string"),
                ("error_code", "错误码", "string"),
                ("n", "次数", "number"),
                ("devices", "设备", "number"),
                ("source", "报错位置", "string"),
                ("stage", "阶段", "string"),
                ("reason", "原因", "string"),
                ("status", "HTTP状态", "string"),
                ("upstream_message", "业务提示", "string"),
                ("upstream_code", "业务码", "string"),
                ("response_kind", "响应类型", "string"),
                ("response_bytes", "字节", "number"),
                ("json_pos", "JSON定位", "string"),
                ("json_types", "JSON类型", "string"),
                ("updated_at", "最近更新", "string"),
            ],
            ds=DIAGNOSTICS_DS,
        )],
        "展示 error_samples 跨设备聚合后的全部 11 项白名单诊断字段（保留 14 天，不输出 install_id，点击单元格可展开查看完整文本，最多 200 行）。",
        {"custom": {"align": "auto", "cellOptions": {"type": "auto"}, "inspect": True, "filterable": True},
         "decimals": 0, "unit": "locale", "noValue": "—"},
        [
            prop_override("日期", ("custom.width", 100), ("custom.filterable", False)),
            prop_override("版本", ("custom.width", 104)),
            prop_override("平台", ("custom.width", 80)),
            prop_override("事件", ("custom.width", 88)),
            prop_override("功能", ("custom.width", 94)),
            prop_override("线路", ("custom.width", 74), ("custom.filterable", False)),
            prop_override("错误码", ("custom.width", 180)),
            prop_override("次数", ("custom.width", 72), ("custom.filterable", False)),
            prop_override("设备", ("custom.width", 68), ("custom.filterable", False)),
            prop_override("报错位置", ("custom.width", 230)),
            prop_override("阶段", ("custom.width", 96)),
            prop_override("原因", ("custom.width", 150)),
            prop_override("HTTP状态", ("custom.width", 90), ("custom.filterable", False)),
            prop_override("业务提示", ("custom.width", 180)),
            prop_override("业务码", ("custom.width", 86)),
            prop_override("响应类型", ("custom.width", 120)),
            prop_override("字节", ("custom.width", 82), ("custom.filterable", False)),
            prop_override("JSON定位", ("custom.width", 92), ("custom.filterable", False)),
            prop_override("JSON类型", ("custom.width", 200)),
            prop_override("最近更新", ("custom.width", 170), ("custom.filterable", False)),
        ],
        {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}},
        ds=DIAGNOSTICS_DS,
    ))

    return {
        "uid": "ubaa-error-diagnostics",
        "title": "UBAA 错误诊断（维护者）",
        "tags": ["ubaa", "diagnostics"],
        "timezone": "Asia/Shanghai",
        "editable": False,
        "graphTooltip": 1,
        "fiscalYearStartMonth": 0,
        "liveNow": False,
        "refresh": "15m",
        "schemaVersion": 41,
        "version": 1,
        "time": {"from": "now-14d/d", "to": "now"},
        "timepicker": {"refresh_intervals": ["5m", "15m", "1h", "6h"]},
        "annotations": {"list": []},
        "links": [],
        "templating": {"list": variables},
        "panels": panels,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--output", type=Path, help="写入的文件；省略时输出到 stdout")
    parser.add_argument(
        "--kind",
        choices=["public", "diagnostics"],
        default=None,
        help="看板类型：public（公开使用情况，默认）或 diagnostics（维护者错误诊断）",
    )
    parser.add_argument(
        "--maintenance",
        action="store_true",
        help="同 --kind diagnostics，生成仅供已授权维护者使用的错误诊断看板",
    )
    args = parser.parse_args()
    if args.kind == "public" and args.maintenance:
        parser.error("--kind public 与 --maintenance 不能同时使用")
    dash = build_maintenance() if (args.maintenance or args.kind == "diagnostics") else build()
    text = json.dumps(dash, ensure_ascii=False, indent=2) + "\n"
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(text, encoding="utf-8")
        print(f"已生成看板：{args.output}")
    else:
        sys.stdout.write(text)


if __name__ == "__main__":
    main()
