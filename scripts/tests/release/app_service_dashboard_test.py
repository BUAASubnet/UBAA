"""验证应用服务使用情况看板与维护者诊断看板生成器及安全边界。"""

import importlib.util
import json
from pathlib import Path
import re
import subprocess
import sys
import unittest


ROOT = Path(__file__).resolve().parents[3]
GENERATOR = ROOT / 'scripts/release/app_service_dashboard.py'
SCHEMA = ROOT / 'docs/contracts/app-service.schema.json'
TIME_MACRO = re.compile(r'\$\{(__from|__to)\}')
TEMPLATE_VAR = re.compile(r'\$\{([^}]+)\}')
SQL_LITERAL = re.compile(r"'(?:''|[^'])*'")
TABLE_REF = re.compile(r'\b(?:FROM|JOIN)\s+([a-z_][a-z0-9_]*)\b', re.IGNORECASE)
FORBIDDEN_OUTPUT_COLS = {'install_id', 'user_key'}
EXPECTED_EXTRA_FEATURES = {'mail', 'repair', 'dormitory', 'health_cloud', 'library_loans', 'hangzhou_cgyy'}
PUBLIC_REQUIRED_VARS = {'platform', 'channel', 'app_version', 'feature'}
DIAGNOSTICS_REQUIRED_VARS = {
    'app_version',
    'platform',
    'channel',
    'event',
    'feature',
    'route',
    'error_kind',
    'error_code',
}
DIAGNOSTICS_ALLOWED_TABLES = {'active_days', 'counter_days', 'error_days', 'error_samples'}
DIAGNOSTICS_FORBIDDEN_TABLES = {'batches', 'erased_installs', 'minute_counts', 'timing_days', 'job_state'}

spec = importlib.util.spec_from_file_location('app_service_dashboard', GENERATOR)
dashboard = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(dashboard)


def all_panels(dash):
    for panel in dash['panels']:
        yield panel
        yield from panel.get('panels', [])


def panel_targets(dash):
    for panel in all_panels(dash):
        for target in panel.get('targets', []):
            yield panel['title'], target


def all_sql_entries(dash):
    for title, target in panel_targets(dash):
        yield f'panel:{title}', target['datasource']['uid'], target['rawSql']
    for var in dash['templating']['list']:
        if var['type'] == 'query':
            yield f"var:{var['name']}:query", var['datasource']['uid'], var['query']
            yield f"var:{var['name']}:definition", var['datasource']['uid'], var['definition']


def strip_literals(sql):
    return SQL_LITERAL.sub("''", sql)


def is_long_timeseries(panel):
    return any(
        target.get('format') == 'time_series'
        and any(column['type'] == 'string' for column in target.get('columns', []))
        for target in panel.get('targets', [])
    )


def cte_names(sql_no_literals):
    names = set()
    for match in re.finditer(r'(?:\bWITH(?:\s+RECURSIVE)?|,)\s*([a-z_][a-z0-9_]*)\s*(?:\([^)]*\))?\s+AS\s*\(', sql_no_literals, re.IGNORECASE):
        names.add(match.group(1).lower())
    return names


def outer_select_clause(raw_sql):
    match = re.match(r'\s*SELECT\s+(.*?)\s+FROM\s+\(', raw_sql, re.IGNORECASE | re.DOTALL)
    return match.group(1) if match else ''


class AppServiceDashboardTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.public = dashboard.build()
        cls.diagnostics = dashboard.build_maintenance()
        cls.dashboards = [
            ('public', cls.public, 'ubaa-telemetry', 'ubaa-postgres', PUBLIC_REQUIRED_VARS),
            ('diagnostics', cls.diagnostics, 'ubaa-error-diagnostics', 'ubaa-diagnostics', DIAGNOSTICS_REQUIRED_VARS),
        ]

    def test_deterministic_output_uids_and_datasources(self):
        self.assertEqual(self.public, dashboard.build())
        self.assertEqual(self.diagnostics, dashboard.build_maintenance())
        for name, dash, uid, ds_uid, _ in self.dashboards:
            with self.subTest(dashboard=name):
                self.assertEqual(dash['uid'], uid)
                for label, target_ds, sql in all_sql_entries(dash):
                    self.assertEqual(target_ds, ds_uid, label)
                    self.assertTrue(sql.strip(), label)

    def test_cli_flags_match_builders(self):
        cases = [
            ([], self.public),
            (['--kind', 'public'], self.public),
            (['--maintenance'], self.diagnostics),
            (['--kind', 'diagnostics'], self.diagnostics),
        ]
        for args, expected in cases:
            with self.subTest(args=args):
                out = subprocess.check_output([sys.executable, str(GENERATOR), *args], text=True)
                self.assertEqual(json.loads(out), expected)

    def test_layout_has_unique_ids_and_no_overlap(self):
        for name, dash, _, _, _ in self.dashboards:
            with self.subTest(dashboard=name):
                panels = list(all_panels(dash))
                ids = [panel['id'] for panel in panels]
                self.assertEqual(len(ids), len(set(ids)))
                cells = {}
                for panel in panels:
                    grid = panel['gridPos']
                    self.assertLessEqual(grid['x'] + grid['w'], 24, panel['title'])
                    for x in range(grid['x'], grid['x'] + grid['w']):
                        for y in range(grid['y'], grid['y'] + grid['h']):
                            self.assertNotIn((x, y), cells, f"{panel['title']} 与 {cells.get((x, y))} 重叠")
                            cells[(x, y)] = panel['title']

    def test_multi_column_queries_keep_declared_order(self):
        for name, dash, _, _, _ in self.dashboards:
            with self.subTest(dashboard=name):
                for panel in all_panels(dash):
                    names = [column['text'] for target in panel.get('targets', []) for column in target['columns']]
                    if len(names) > 1 and not is_long_timeseries(panel):
                        organize = panel['transformations'][0]
                        self.assertEqual(organize['id'], 'organize')
                        self.assertEqual(list(organize['options']['indexByName']), names, panel['title'])

    def test_feature_labels_cover_all_26_schema_features(self):
        schema = json.loads(SCHEMA.read_text(encoding='utf-8'))
        schema_features = set(schema['$defs']['feature']['enum'])
        feature_keys = [key for key, _ in dashboard.FEATURES]
        feature_labels = [label for _, label in dashboard.FEATURES]

        self.assertEqual(len(schema_features), 26)
        self.assertEqual(len(feature_keys), 26)
        self.assertEqual(set(feature_keys), schema_features)
        self.assertTrue(EXPECTED_EXTRA_FEATURES.issubset(schema_features))
        self.assertEqual(len(set(feature_labels)), 26)
        self.assertTrue(all(label.strip() for label in feature_labels))
        self.assertNotIn('其他', feature_labels)

        feature_var = next(v for v in self.public['templating']['list'] if v['name'] == 'feature')
        pairs = [item.strip() for item in feature_var['query'].split(',')]
        self.assertEqual(len(pairs), 26)
        self.assertEqual(
            {tuple(pair.split(' : ')) for pair in pairs},
            {(label, key) for key, label in dashboard.FEATURES},
        )

    def test_required_variables_and_safe_sql_interpolation(self):
        for name, dash, _, _, required_vars in self.dashboards:
            with self.subTest(dashboard=name):
                vars_by_name = {var['name']: var for var in dash['templating']['list']}
                self.assertEqual(set(vars_by_name), required_vars)
                for var_name, var in vars_by_name.items():
                    self.assertTrue(var['multi'], var_name)
                    self.assertTrue(var['includeAll'], var_name)
                    self.assertEqual(var['allValue'], "'__all'", var_name)
                    self.assertEqual(var['current']['value'], ['$__all'], var_name)
                    if var['type'] == 'query':
                        self.assertEqual(var['query'], var['definition'], var_name)

                for label, _, sql in all_sql_entries(dash):
                    self.assertIsNone(TIME_MACRO.search(sql), label)
                    self.assertNotIn(':csv', sql, label)
                    self.assertNotIn(':raw', sql, label)
                    self.assertNotRegex(sql, r"'\$\{[^}]+\}'", label)
                    for match in TEMPLATE_VAR.finditer(sql):
                        expr = match.group(1)
                        self.assertTrue(expr.endswith(':sqlstring'), f'{label}: 不安全的变量插值 ${{{expr}}}')
                        var_name = expr[:-len(':sqlstring')]
                        self.assertIn(var_name, required_vars, f'{label}: 未声明变量 {var_name}')

    def test_no_raw_install_id_or_user_key_output_columns(self):
        for name, dash, _, _, _ in self.dashboards:
            with self.subTest(dashboard=name):
                for title, target in panel_targets(dash):
                    for col in target['columns']:
                        self.assertNotIn(col['selector'].lower(), FORBIDDEN_OUTPUT_COLS, title)
                        self.assertNotIn(col['text'].lower(), FORBIDDEN_OUTPUT_COLS, title)
                    outer = outer_select_clause(target['rawSql'])
                    self.assertTrue(outer, title)
                    for forbidden in FORBIDDEN_OUTPUT_COLS:
                        self.assertNotRegex(outer, rf'\b{forbidden}\b', f'{title}: 外层投影包含 {forbidden}')

    def test_datasource_table_isolation(self):
        for label, _, sql in all_sql_entries(self.public):
            cleaned = strip_literals(sql)
            self.assertNotRegex(cleaned, r'\berror_samples\b', f'{label}: ubaa-postgres 不得引用 error_samples')

        for label, _, sql in all_sql_entries(self.diagnostics):
            cleaned = strip_literals(sql)
            for forbidden in DIAGNOSTICS_FORBIDDEN_TABLES:
                self.assertNotRegex(cleaned, rf'\b{forbidden}\b', f'{label}: ubaa-diagnostics 不得引用 {forbidden}')
            allowed = DIAGNOSTICS_ALLOWED_TABLES | cte_names(cleaned)
            referenced = {match.group(1).lower() for match in TABLE_REF.finditer(cleaned)}
            # 排除子查询别名 q 等非表名；所有物理表必须落入 4 张诊断授权表内。
            referenced.discard('q')
            self.assertTrue(
                referenced.issubset(allowed),
                f'{label}: 存在未授权表引用 {referenced - allowed}',
            )

    def test_version_and_cohort_panels_show_full_scrollable_list_without_other(self):
        by_title = {panel['title']: panel for panel in all_panels(self.public)}
        for title, value_col in (('版本分布', '设备'), ('用户年级', '用户')):
            with self.subTest(panel=title):
                panel = by_title[title]
                self.assertEqual(panel['type'], 'table')
                overrides = {
                    ov['matcher']['options']: {p['id']: p['value'] for p in ov['properties']}
                    for ov in panel['fieldConfig']['overrides']
                }
                self.assertEqual(overrides[value_col]['custom.cellOptions']['type'], 'gauge')
                sql = panel['targets'][0]['rawSql']
                self.assertNotIn("'其他'", sql)

    def test_no_hardcoded_dark_background(self):
        for name, dash, _, _, _ in self.dashboards:
            with self.subTest(dashboard=name):
                serialized = json.dumps(dash, ensure_ascii=False).lower()
                self.assertNotIn('#1a1a19', serialized)


if __name__ == '__main__':
    unittest.main()
