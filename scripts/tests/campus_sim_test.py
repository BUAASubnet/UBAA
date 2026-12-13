"""双端模拟校园启动器隔离测试，不构建、启动设备或读取凭据。"""
import http.client
import json
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch
from contextlib import contextmanager

from scripts.build import campus_sim as sim


class CampusSimTests(unittest.TestCase):
    def test_only_booted_ios(self):
        devices = {'devices': {
            'com.apple.CoreSimulator.SimRuntime.iOS-26-0': [
                {'udid': 'ok', 'state': 'Booted'}, {'udid': 'off', 'state': 'Shutdown'}],
            'com.apple.CoreSimulator.SimRuntime.tvOS-26-0': [{'udid': 'tv', 'state': 'Booted'}]}}
        self.assertEqual('ok', sim.simulator(devices, None))
        for invalid in ('tv', 'off', 'device'):
            with self.assertRaises(SystemExit):
                sim.simulator(devices, invalid)

    def test_release_or_user_application_is_never_launched(self):
        with tempfile.TemporaryDirectory() as tmp:
            product = Path(tmp) / 'Runner.app'
            product.mkdir()
            for name, platform in [('cn.edu.ubaa', 'iphonesimulator'), (sim.ID, 'iphoneos'), (sim.ID, 'iphonesimulator')]:
                (product / 'Info.plist').write_bytes(plistlib.dumps({
                    'CFBundleIdentifier': name, 'DTPlatformName': platform, 'CFBundleExecutable':'Runner'}))
                if name == sim.ID and platform == 'iphonesimulator':
                    self.assertEqual('Runner', sim.verify_product(product, 'ios'))
                else:
                    with self.assertRaises(SystemExit):
                        sim.verify_product(product, 'ios')

    def test_build_uses_isolated_debug_entry_without_runtime_values(self):
        with patch.object(sim.subprocess, 'run') as run, patch.dict(os.environ, {'UBAA_AI_API_KEY':'hidden', 'UBAA_FLUTTER_HOME': str(Path.cwd() / 'sdk')}):
            for device, platform in [(None, 'macos'), ('fixture', 'ios')]:
                sim.build(platform, device, Path('/temp/isolated'))
                args = run.call_args.args[0]
                self.assertIn('Debug', args)
                self.assertIn('CODE_SIGN_IDENTITY=-', args)
                self.assertIn('CODE_SIGN_ENTITLEMENTS=', args)
                self.assertIn('DEVELOPMENT_TEAM=', args)
                self.assertNotIn('CODE_SIGNING_ALLOWED=NO', args)
                self.assertIn('UBAA_SIM_BUILD=1', args)
                self.assertIn('FLUTTER_TARGET=tool/campus_sim/main.dart', args)
                self.assertIn('BUILD_DIR=' + str(Path('/temp/isolated/Build/Products')), args)
                self.assertNotIn('hidden', str(run.call_args_list))
                self.assertNotIn('UBAA_SIM_CODE', str(run.call_args_list))

    def test_environment_is_filtered(self):
        with patch.dict(os.environ, {'UBAA_CONFIG_DIR':'real', 'UBAA_AI_API_KEY':'hidden', 'SIMCTL_CHILD_TOKEN':'hidden'}):
            self.assertNotIn('hidden', sim.child_env().values())
            self.assertNotIn('UBAA_CONFIG_DIR', sim.child_env())

    def test_receivers_keep_identity_on_restart_only(self):
        target = 'https://receiver.invalid'
        @contextmanager
        def relay(live=False, *, port=0, on_recipient=None):
            if live:
                port = on_recipient(target, 'private-model')
            yield {'apiKey': 'one-off', 'baseUrl':f'http://127.0.0.1:{port or (4501 if live else 4502)}', 'model':'demo'}

        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp) / 'relays.json'
            with sim.receivers(relay, state, True) as first:
                self.assertNotEqual(first[0]['recipient'], first[1]['recipient'])
            with sim.receivers(relay, state, True) as second:
                self.assertEqual(first, second)
            target = 'https://another.invalid'
            with sim.receivers(relay, state, True) as after:
                self.assertNotEqual(first[0]['recipient'], after[0]['recipient'])
                self.assertEqual(first[1], after[1])
            for secret in ['private-model', 'one-off', 'https://']:
                self.assertNotIn(secret, state.read_text())

    def test_one_time_handoff(self):
        profile = {'apiKey': 'fixture', 'baseUrl':'http://127.0.0.1:3247', 'model':'demo'}
        with sim.handoff(profile) as (port, code):
            for ticket, allowed in [('wrong', False), (code, True), (code, False)]:
                with self.subTest(allowed=allowed):
                    conn = http.client.HTTPConnection('127.0.0.1', port, timeout=2)
                    conn.request('POST', '/', headers={'Authorization':'Bearer '+ticket})
                    response = conn.getresponse()
                    body = response.read()
                    conn.close()
                    if allowed:
                        self.assertEqual(json.loads(body), profile)
                    else:
                        self.assertNotEqual(response.status, 200)
                        self.assertNotIn(b'fixture', body)
