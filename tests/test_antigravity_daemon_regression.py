import ctypes
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

from test_codex_limits import USAGE


class AntigravityDaemonRegressionTests(unittest.TestCase):
    def process(self):
        return {"pid": 4321, "kind": "ide", "csrf_token": "", "ports": [51213],
                "extension_port": None, "extension_csrf_token": None}

    def hub_endpoints(self, *, token="live-hub", http_port=51213, https_flag=0):
        command = ("4321 /Applications/Antigravity.app/Contents/Resources/bin/language_server "
                   f"--standalone --subclient_type hub --https_server_port {https_flag}")
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "hub_test.json").write_text(json.dumps({
                "pid": 4321, "csrfToken": token, "httpPort": http_port,
            }))
            with mock.patch.object(USAGE, "ANTIGRAVITY_DAEMON_DIRS", [tmp]), \
                 mock.patch.object(USAGE, "_IS_WINDOWS", False), \
                 mock.patch.object(USAGE, "_antigravity_scan_recently_empty", return_value=False), \
                 mock.patch.object(USAGE, "_record_antigravity_scan"), \
                 mock.patch.object(USAGE.subprocess, "run", return_value=mock.Mock(stdout=command)), \
                 mock.patch.object(USAGE, "_antigravity_pid_alive", return_value=True), \
                 mock.patch.object(USAGE, "_antigravity_listening_ports", return_value=[51212, 51213]), \
                 mock.patch.object(USAGE, "_antigravity_proc_env", return_value={
                     "ANTIGRAVITY_SERVER_CSRF_TOKEN": "live-hub",
                 }), mock.patch.object(USAGE, "_atomic_write_json") as save:
                process, = USAGE._antigravity_running_processes()
                self.assertEqual(save.call_args.args[1]["credentials"], {})
                return USAGE._antigravity_endpoints(process)

    def test_dynamic_hub_keeps_verified_http_endpoint_with_matching_environment(self):
        # Antigravity 2.42 advertises HTTP only even with --https_server_port 0.
        self.assertEqual(self.hub_endpoints(), [("http", 51213, "live-hub", True)])

    def test_http_requires_a_matching_daemon_and_cannot_override_pinned_https(self):
        for kwargs in ({"token": "old-hub"}, {"http_port": 59999}):
            with self.subTest(**kwargs):
                self.assertEqual(self.hub_endpoints(**kwargs), [
                    ("https", 51212, "live-hub", True), ("https", 51213, "live-hub", True)])
        self.assertEqual(self.hub_endpoints(https_flag=51212), [("https", 51212, "live-hub", True)])

    def test_known_process_ignores_daemon_with_no_matching_live_port(self):
        process = self.process()
        stale = {"pid": 4321, "token": "stale-fixture", "ports": [54570]}
        with mock.patch.object(USAGE, "_antigravity_pid_alive", return_value=True), \
             mock.patch.object(USAGE, "_antigravity_listening_ports", return_value=[51213]):
            merged = USAGE._antigravity_merge_daemon_processes([process], [stale])
            endpoints = USAGE._antigravity_endpoints(merged[0])
        self.assertEqual(merged[0]["csrf_token"], "", "A stale daemon must not supply credentials")
        self.assertEqual({row[1] for row in endpoints}, {51213})

    def test_stale_daemon_does_not_shadow_a_later_valid_file(self):
        process = self.process()
        stale = {"pid": 4321, "token": "stale-fixture", "ports": [54570]}
        valid = {"pid": 4321, "token": "current-fixture", "ports": [51213]}
        with mock.patch.object(USAGE, "_antigravity_pid_alive", return_value=True), \
             mock.patch.object(USAGE, "_antigravity_listening_ports", return_value=[51213]):
            merged = USAGE._antigravity_merge_daemon_processes([process], [stale, valid])
        self.assertEqual(merged[0]["csrf_token"], "current-fixture")

    def test_windows_daemon_discovery_uses_read_only_process_queries(self):
        kernel = mock.Mock()
        kernel.OpenProcess.return_value = 99

        def status(_handle, code):
            code._obj.value = 259
            return True

        kernel.GetExitCodeProcess.side_effect = status
        with tempfile.TemporaryDirectory() as directory:
            Path(directory, "ls_fixture.json").write_text(json.dumps({
                "pid": 4321, "httpsPort": 51213, "csrfToken": "windows-fixture",
            }))
            with mock.patch.object(USAGE, "_IS_WINDOWS", True), \
                 mock.patch.object(ctypes, "WinDLL", return_value=kernel, create=True), \
                 mock.patch.object(USAGE.os, "kill", side_effect=AssertionError("must not terminate a Windows process")), \
                 mock.patch.object(USAGE, "ANTIGRAVITY_DAEMON_DIRS", [directory]), \
                 mock.patch.object(USAGE, "_windows_powershell", return_value="51213\n"):
                entries = USAGE._antigravity_daemon_credentials()
                processes = USAGE._antigravity_merge_daemon_processes([], entries)
                self.assertEqual(processes[0]["csrf_token"], "windows-fixture")
                self.assertEqual(processes[0]["ports"], [51213])
        self.assertTrue(kernel.CloseHandle.called)
        self.assertEqual(kernel.OpenProcess.call_args.args, (0x1000, False, 4321))

    def test_windows_exited_process_closes_handle_and_never_supplies_credentials(self):
        kernel = mock.Mock()
        kernel.OpenProcess.return_value = 99
        kernel.GetExitCodeProcess.return_value = False
        with mock.patch.object(USAGE, "_IS_WINDOWS", True), \
             mock.patch.object(ctypes, "WinDLL", return_value=kernel, create=True):
            self.assertFalse(USAGE._antigravity_pid_alive(4321))
        kernel.CloseHandle.assert_called_once_with(99)

    @unittest.skipUnless(sys.platform == "win32", "Real Win32 process query requires Windows")
    def test_actual_windows_process_can_be_queried_without_termination(self):
        self.assertTrue(USAGE._antigravity_pid_alive(os.getpid()))


if __name__ == "__main__":
    unittest.main()
