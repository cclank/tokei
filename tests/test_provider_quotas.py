import base64
import json
import os
import sqlite3
import tempfile
import threading
import unittest
from contextlib import closing
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE


def _jwt(payload):
    def encode(value):
        raw = json.dumps(value, separators=(",", ":")).encode("utf-8")
        return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")

    return f"{encode({'alg': 'none'})}.{encode(payload)}.signature"


class ProviderQuotaTests(unittest.TestCase):
    def setUp(self):
        self.old_user_dir = USAGE._USER_DIR
        self.old_cache = getattr(USAGE, "PROVIDER_QUOTA_CACHE", None)
        self.old_scan_cache = getattr(USAGE, "ANTIGRAVITY_SCAN_CACHE", None)
        self.old_credentials_cache = USAGE.ANTIGRAVITY_CREDENTIALS_CACHE
        self.old_env = dict(USAGE.os.environ)

    def tearDown(self):
        USAGE._USER_DIR = self.old_user_dir
        if self.old_cache is not None:
            USAGE.PROVIDER_QUOTA_CACHE = self.old_cache
        if self.old_scan_cache is not None:
            USAGE.ANTIGRAVITY_SCAN_CACHE = self.old_scan_cache
        USAGE.ANTIGRAVITY_CREDENTIALS_CACHE = self.old_credentials_cache
        USAGE.os.environ.clear()
        USAGE.os.environ.update(self.old_env)

    def isolate_cache(self, root):
        USAGE._USER_DIR = str(root)
        USAGE.PROVIDER_QUOTA_CACHE = str(root / "provider_quota_cache.json")
        USAGE.ANTIGRAVITY_SCAN_CACHE = str(root / "antigravity_scan_cache.json")
        USAGE.ANTIGRAVITY_CREDENTIALS_CACHE = str(root / "antigravity_credentials.json")

    def test_streamed_account_arrives_while_first_instance_is_pending(self):
        import threading
        slow_released = threading.Event()
        slow_finished = threading.Event()
        slow_id = USAGE._provider_credential_marker("antigravity-account", "slow")
        cached = {"account": "Slow", "account_id": slow_id, "available": True, "updated": int(USAGE._time.time())}
        fresh = dict(cached, account="Fast", account_id="fast")
        saved = {"quota": cached, "marker": "s", "endpoint": 0}
        def fetch(process, saved_by_marker, retries, now):
            if process["pid"] == 1:
                released = slow_released.wait(2)
                slow_finished.set()
                if not released:
                    raise AssertionError("the first account blocked the second account's update")
                return {"quota": dict(cached, stale=True), "marker": "s"}, RuntimeError("timeout")
            return {"quota": fresh, "marker": "f", "endpoint": 0}, None
        received = []
        def preview(line, *, flush):
            self.assertTrue(flush)
            self.assertFalse(slow_finished.is_set())
            prefix, payload = line.split("\t", 1)
            self.assertEqual(prefix, "antigravity")
            received.append(json.loads(payload))
            slow_released.set()
        with mock.patch.object(USAGE, "_provider_quota_enabled", return_value=True), \
             mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[{"pid": 1}, {"pid": 2}]), \
             mock.patch.object(USAGE, "_cached_provider_quota", return_value={"entries": [saved]}), \
             mock.patch.object(USAGE, "_save_provider_quota_cache"), \
             mock.patch.object(USAGE, "_antigravity_instance_quota", side_effect=fetch), \
             mock.patch.object(USAGE.sys, "argv", ["usage", "--json", "--stream-antigravity"]), \
             mock.patch("builtins.print", side_effect=preview):
            final = USAGE.scan_antigravity_quota()
        self.assertEqual(len(received), 1)
        self.assertTrue(slow_released.is_set())
        self.assertEqual([(q["account_id"], q.get("stale", False)) for q in received[0]["accounts"]],
                         [("fast", False), (slow_id, True)])
        self.assertEqual(final["account_id"], "fast")
        self.assertEqual([q["updated"] for q in final["accounts"]], [fresh["updated"], cached["updated"]])

    def test_provider_queries_are_opt_in_except_local_antigravity(self):
        with tempfile.TemporaryDirectory() as tmp:
            USAGE._USER_DIR = tmp
            Path(tmp, "config.json").write_text("{}", encoding="utf-8")
            self.assertFalse(USAGE._provider_quota_enabled("cursor"))
            self.assertFalse(USAGE._provider_quota_enabled("grok_bot"))
            self.assertFalse(USAGE._provider_quota_enabled("zed"))
            self.assertFalse(USAGE._provider_quota_enabled("sub2api"))
            self.assertFalse(USAGE._provider_quota_enabled("zai"))
            self.assertFalse(USAGE._provider_quota_enabled("opencode_go"))
            self.assertTrue(USAGE._provider_quota_enabled("antigravity"))

            Path(tmp, "config.json").write_text(
                json.dumps({"cursor_quota_enabled": True}), encoding="utf-8")
            self.assertTrue(USAGE._provider_quota_enabled("cursor"))
            with mock.patch.dict(USAGE.os.environ, {"TOKEI_CURSOR_QUOTA": "0"}):
                self.assertFalse(USAGE._provider_quota_enabled("cursor"))

    def test_opencode_go_credentials_require_opt_in(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {}, clear=True), \
             mock.patch.object(USAGE, "_opencode_go_key") as key, \
             mock.patch.object(USAGE, "_scan_opencode_go_console_quota", return_value=None) as console, \
             mock.patch.object(USAGE, "_opencode_go_usage_request") as request:
            self.isolate_cache(Path(tmp))
            config = Path(tmp, "config.json")
            config.write_text('{"opencode_go_quota_enabled":"false"}', encoding="utf-8")
            self.assertEqual(USAGE.scan_opencode_go_quota(), {})
            key.assert_not_called()
            console.assert_not_called()
            config.write_text('{"opencode_go_quota_enabled":true}', encoding="utf-8")
            key.return_value = None
            self.assertEqual(USAGE.scan_opencode_go_quota()["status"], "missing_key")
            key.return_value = "fixture-key\r\nInvalid header"
            self.assertEqual(USAGE.scan_opencode_go_quota()["status"], "invalid_key")
            console.assert_called_once_with()
            request.assert_not_called()

    def test_opencode_go_reuses_running_service_for_the_active_official_workspace(self):
        password = "local-service-fixture"
        workspace = "workspace-fixture"
        info = {"version": "2.4.3", "pid": 1234}
        reset = int(datetime.now().timestamp() + 3600)
        meters = {
            name: {"percent": used, "resetsAt": reset * 1000}
            for name, used in (("rolling", 0), ("weekly", 31.5), ("monthly", 100))
        }
        requests = []
        paths = ("/api/info", "/api/experimental/usage/limits")

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                requests.append((self.path, self.headers.get("Authorization")))
                payload = info if self.path == paths[0] else {"data": {
                    "workspace": {"id": workspace}, "go": meters,
                    "budgets": [{"name": "budget-fixture"}],
                }}
                self.send_response(200)
                self.end_headers()
                self.wfile.write(json.dumps(payload).encode("utf-8"))

            def log_message(self, _format, *_args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)

        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {
                "TOKEI_OPENCODE_GO_QUOTA": "1", "XDG_STATE_HOME": tmp,
                "HTTP_PROXY": "http://127.0.0.1:1",
                "TOKEI_OPENCODE_GO_API_KEY": "retired-fixture", "TOKEI_OPENCODE_GO_REQUIRES_OVERRIDE": "1",
        }, clear=True), mock.patch.object(USAGE, "_opencode_db_paths", return_value=[str(Path(tmp, "opencode.db"))]), \
             mock.patch.object(USAGE, "_PIPED_PROVIDER_KEYS", {"TOKEI_OPENCODE_GO_API_KEY": ""}), \
             mock.patch.object(USAGE, "_opencode_go_usage_request") as key_request:
            self.isolate_cache(Path(tmp))
            registration = Path(tmp, "opencode", "service.json")
            registration.parent.mkdir()
            service = {**info, "id": "service-fixture", "password": password,
                       "url": f"http://localhost:{server.server_port}"}

            def write_registration():
                registration.write_text(json.dumps(service), encoding="utf-8")
                registration.chmod(0o600)

            credential = {"type": "oauth", "access": "oauth-fixture",
                          "metadata": {"orgID": workspace, "server": "https://opencode.ai/console"}}
            with closing(sqlite3.connect(Path(tmp, "opencode.db"))) as db:
                db.execute("CREATE TABLE credential (id TEXT, integration_id TEXT, value TEXT, "
                           "active INTEGER, time_created INTEGER, time_updated INTEGER)")
                db.execute("INSERT INTO credential VALUES (?, 'opencode', ?, 1, 1, 1)",
                           ("account-fixture", json.dumps(credential)))
                db.commit()
                write_registration()
                quota = USAGE.scan_opencode_go_quota()
                self.assertTrue(quota["available"])
                self.assertEqual([w["id"] for w in quota["windows"]], [
                    "opencode-go-5h", "opencode-go-weekly", "opencode-go-monthly"])
                self.assertEqual([w["used_pct"] for w in quota["windows"]], [0, 31.5, 100])
                self.assertEqual([w["reset"] for w in quota["windows"]], [reset] * 3)
                self.assertEqual(USAGE.scan_opencode_go_quota(), quota)
                expected_auth = "Basic " + base64.b64encode(f"opencode:{password}".encode()).decode()
                self.assertEqual(requests, [(path, expected_auth) for path in paths])
                cache = Path(USAGE.PROVIDER_QUOTA_CACHE).read_text(encoding="utf-8")
                for private in (password, expected_auth, workspace, "oauth-fixture", "budget-fixture"):
                    self.assertNotIn(private, cache)

                credential["metadata"]["server"] = "https://other.example/console"
                db.execute("UPDATE credential SET value = ?", (json.dumps(credential),))
                db.commit()
                self.assertEqual(USAGE.scan_opencode_go_quota()["status"], "missing_key")
                self.assertEqual(len(requests), 2)

                credential["metadata"] = {"orgID": "other-workspace", "server": "https://opencode.ai/console"}
                db.execute("UPDATE credential SET value = ?", (json.dumps(credential),))
                db.commit()
                self.assertEqual(USAGE.scan_opencode_go_quota()["status"], "unavailable")
                self.assertEqual(len(requests), 4)
                service.update(id="stale-service", pid=4321)
                write_registration()
                self.assertEqual(USAGE.scan_opencode_go_quota()["status"], "unavailable")
                self.assertEqual(requests[4:], [(paths[0], expected_auth)])

                service["url"] = "http://other.example:8080"
                write_registration()
                self.assertEqual(USAGE.scan_opencode_go_quota()["status"], "missing_key")
                self.assertEqual(len(requests), 5)
                key_request.assert_not_called()

    def test_opencode_go_uses_the_active_local_go_key_or_opencode_environment(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {}, clear=True), \
             mock.patch.object(USAGE, "_opencode_data_dirs", return_value=[tmp]), \
             mock.patch.object(USAGE, "_opencode_db_paths", return_value=[]), \
             mock.patch.object(USAGE, "_PIPED_PROVIDER_KEYS", {}):
            auth = Path(tmp, "auth.json")
            v1 = {"opencode": {"type": "api", "key": "other-provider"}}
            auth.write_text(json.dumps(v1), encoding="utf-8")
            self.assertFalse(USAGE._opencode_go_key())
            v1["opencode-go"] = {"type": "api", "key": "legacy-fixture"}
            auth.write_text(json.dumps(v1), encoding="utf-8")
            self.assertEqual(USAGE._opencode_go_key(), "legacy-fixture")

            db = Path(tmp, "custom-opencode.db")
            with closing(sqlite3.connect(db)) as connection, connection:
                connection.execute("CREATE TABLE credential (id TEXT, integration_id TEXT, "
                                   "value TEXT, active INTEGER, time_created INTEGER)")
                connection.executemany("INSERT INTO credential VALUES (?, ?, ?, ?, ?)", [
                    ("one", "opencode-go", '{"type":"key","key":"active-fixture"}', 1, 1),
                    ("two", "opencode-go", '{"type":"key","key":"inactive-fixture"}', 0, 2),
                    ("three", "opencode", '{"type":"key","key":"unrelated-fixture"}', 1, 3),
                ])
            original_db = db.read_bytes()
            with mock.patch.dict(os.environ, {"OPENCODE_DB": db.name}):
                self.assertEqual(USAGE._opencode_go_key(), "active-fixture")
                self.assertEqual(db.read_bytes(), original_db)
                with closing(sqlite3.connect(db)) as connection, connection:
                    connection.execute("DELETE FROM credential WHERE integration_id = 'opencode-go'")
                self.assertFalse(USAGE._opencode_go_key())
                with mock.patch.dict(os.environ, {"OPENCODE_GO_API_KEY": "opencode-fixture"}):
                    self.assertEqual(USAGE._opencode_go_key(), "opencode-fixture")

    def test_opencode_go_uses_official_used_percent_and_reset(self):
        payload = {"usage": {
            "monthly": {"percent": 0, "resetsAt": "2026-12-01T00:00:00.000Z"},
            "rolling": {"percent": 30, "resetsAt": "2026-11-21T23:00:00+08:00"},
            "weekly": {"percent": 100, "status": "rate-limited", "resetsAt": "2026-11-23T00:00:00Z"},
            "unknown": {"percent": 10, "resetsAt": "2026-12-01T00:00:00Z"},
        }}
        quota = USAGE._normalize_opencode_go_quota(payload, 123)
        self.assertTrue(quota["available"])
        self.assertEqual(quota["updated"], 123)
        self.assertEqual([w["id"] for w in quota["windows"]], [
            "opencode-go-5h", "opencode-go-weekly", "opencode-go-monthly"])
        self.assertEqual([w["used_pct"] for w in quota["windows"]], [30, 100, 0])
        self.assertEqual([w["window_minutes"] for w in quota["windows"]], [300, 10080, None])
        self.assertEqual(quota["windows"][0]["reset"],
                         int(datetime(2026, 11, 21, 15, tzinfo=timezone.utc).timestamp()))
        for invalid in [None, False, "30", -1, 101]:
            payload["usage"]["rolling"]["percent"] = invalid
            self.assertEqual(len(USAGE._normalize_opencode_go_quota(payload, 123)["windows"]), 2)
        payload["usage"]["weekly"]["resetsAt"] = "not a timestamp"
        self.assertEqual(len(USAGE._normalize_opencode_go_quota(payload, 123)["windows"]), 1)
        self.assertFalse(USAGE._normalize_opencode_go_quota({"usage": []}, 123)["available"])

    def test_opencode_go_locked_database_does_not_read_older_credentials(self):
        with tempfile.TemporaryDirectory() as tmp, \
             mock.patch.dict(os.environ, {"TOKEI_OPENCODE_GO_QUOTA": "1",
                                        "OPENCODE_API_KEY": "different-fixture"}, clear=True), \
             mock.patch.object(USAGE, "_PIPED_PROVIDER_KEYS", {}), \
             mock.patch.object(USAGE, "_opencode_go_usage_request") as request:
            db = Path(tmp, "go-fixture.db")
            with closing(sqlite3.connect(db)) as writer, \
                 mock.patch.object(USAGE, "_opencode_db_paths", return_value=[str(db)]):
                writer.execute("CREATE TABLE credential (id TEXT, integration_id TEXT, "
                               "value TEXT, active INTEGER, time_created INTEGER)")
                writer.execute("INSERT INTO credential VALUES (?, ?, ?, ?, ?)",
                               ("1", "opencode-go", '{"type":"key","key":"legacy-fixture"}', 1, 1))
                writer.commit()
                writer.execute("BEGIN EXCLUSIVE")
                self.assertEqual(USAGE.scan_opencode_go_quota()["status"], "unavailable")
            request.assert_not_called()

    def test_opencode_go_dispatcher_requires_a_live_usage_request(self):
        quota = {"available": True}
        with mock.patch.object(USAGE, "_provider_quota_enabled", side_effect=lambda name: name == "opencode_go"), \
             mock.patch.object(USAGE, "scan_opencode_go_quota", return_value=quota) as scan:
            self.assertEqual(USAGE.scan_provider_quotas()["opencode_go"], {})
            scan.assert_not_called()
            self.assertEqual(USAGE.scan_provider_quotas(opencode_go_quota=True)["opencode_go"], quota)
            scan.assert_called_once()

    def test_opencode_go_caches_by_key_and_handles_rejections_without_leaking_credentials(self):
        now = datetime(2026, 11, 21, 14, tzinfo=timezone.utc)
        meters = {"usage": {"rolling": {"percent": 37, "resetsAt": "2026-11-21T14:02:00Z"}}}
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {
                "TOKEI_OPENCODE_GO_QUOTA": "1"}, clear=True), \
             mock.patch.object(USAGE, "_opencode_go_key", return_value="private-fixture-a") as key, \
             mock.patch.object(USAGE, "datetime", wraps=datetime) as clock, \
             mock.patch.object(USAGE, "_opencode_go_usage_request", return_value=(200, meters)) as request:
            self.isolate_cache(Path(tmp))
            clock.now.return_value = now
            legacy_marker = USAGE._provider_credential_marker("opencode_go", key.return_value)
            USAGE._save_provider_quota_cache(
                "opencode_go", legacy_marker, {"available": False, "status": "no_subscription"},
                fetched_at=int(now.timestamp()), cache_unavailable=True)
            quota = USAGE.scan_opencode_go_quota()
            self.assertEqual(quota["windows"][0]["used_pct"], 37)
            request.assert_called_once_with("private-fixture-a")
            self.assertEqual(USAGE.scan_opencode_go_quota(), quota)
            self.assertEqual(request.call_count, 1)

            # An elapsed reset triggers a new fetch even inside the normal TTL.
            clock.now.return_value += timedelta(minutes=2)
            request.side_effect = TimeoutError("opaque-error-body private-fixture-a")
            stale = USAGE.scan_opencode_go_quota()
            self.assertTrue(stale["stale"])
            self.assertEqual(USAGE.scan_opencode_go_quota(), stale)
            self.assertEqual(request.call_count, 2)

            key.return_value = "private-fixture-b"
            self.assertEqual(USAGE.scan_opencode_go_quota()["status"], "unavailable")
            request.side_effect = None
            for code, payload, status in [
                (403, {"cloudflare_error": True, "error_code": 1010}, "unavailable"),
                (403, {"type": "error", "error": {"type": "ForbiddenError"}}, "unavailable"),
                (401, {"type": "error", "error": {"type": "AuthError"}}, "invalid_key"),
                (403, {"type": "error", "error": {
                    "type": "EntitlementError", "message": "opaque-error-body"}}, "no_subscription"),
            ]:
                clock.now.return_value += timedelta(minutes=6)
                request.return_value = (code, payload)
                self.assertEqual(USAGE.scan_opencode_go_quota()["status"], status)
                before = request.call_count
                self.assertEqual(USAGE.scan_opencode_go_quota()["status"], status)
                self.assertEqual(request.call_count, before)
            cache = Path(USAGE.PROVIDER_QUOTA_CACHE).read_text(encoding="utf-8")
            self.assertNotIn("private-fixture", cache)
            self.assertNotIn("opaque-error-body", cache)

    def test_opencode_go_curl_passes_only_network_settings_and_pipes_the_key(self):
        key = "private-fixture"
        network = {
            "HTTPS_PROXY": "http://proxy.fixture:8080",
            "NO_PROXY": "localhost",
            "CURL_CA_BUNDLE": "ca.fixture",
        }
        parent_environment = {
            **network,
            "OPENCODE_API_KEY": key,
            "TOKEI_OPENCODE_GO_API_KEY": key,
            "TOKEI_ZED_ACCESS_TOKEN": "zed-fixture",
            "UNRELATED_TOOL_TOKEN": "other-fixture",
            "SSLKEYLOGFILE": "keylog.fixture",
            "LD_PRELOAD": "loader.fixture",
            "DYLD_INSERT_LIBRARIES": "loader.fixture",
            "PATH": "path.fixture",
        }
        with mock.patch.dict(os.environ, parent_environment, clear=True), \
             mock.patch.object(USAGE, "_IS_WINDOWS", False), \
             mock.patch.object(USAGE, "_first_existing_file", return_value="/usr/bin/curl"), \
             mock.patch.object(USAGE.subprocess, "run", return_value=mock.Mock(
                 returncode=0, stdout=b'{"error_code":1010}\n403')) as run:
            self.assertEqual(USAGE._opencode_go_usage_request(key), (403, {"error_code": 1010}))
        argv = run.call_args.args[0]
        self.assertEqual(argv[:2], ["/usr/bin/curl", "-q"])
        self.assertEqual(argv[-2:], ["--url", "https://opencode.ai/inference/go/v1/usage"])
        self.assertNotIn(key, " ".join(argv))
        self.assertNotIn("--location", argv)
        self.assertEqual(argv[argv.index("--header") + 1], "@-")
        self.assertEqual(run.call_args.kwargs["input"], b"Authorization: Bearer private-fixture\n")
        self.assertEqual(run.call_args.kwargs["env"], network)

    def test_opencode_go_uses_the_windows_system_directory_for_curl(self):
        import ctypes

        with tempfile.TemporaryDirectory() as tmp:
            system_dir = Path(tmp, "Windows", "System32")
            curl = str(system_dir / "curl.exe")

            def get_system_directory(buffer, size):
                self.assertLess(len(str(system_dir)), size)
                buffer.value = str(system_dir)
                return len(buffer.value)

            kernel32 = mock.Mock(GetSystemDirectoryW=get_system_directory)
            with mock.patch.dict(os.environ, {"SystemRoot": str(Path(tmp, "untrusted"))}, clear=True), \
                 mock.patch.object(ctypes, "windll", mock.Mock(kernel32=kernel32), create=True), \
                 mock.patch.object(USAGE, "_IS_WINDOWS", True), \
                 mock.patch.object(USAGE, "_first_existing_file", return_value=curl) as find, \
                 mock.patch.object(USAGE.subprocess, "run", return_value=mock.Mock(
                     returncode=0, stdout=b'{}\n200')) as run:
                self.assertEqual(USAGE._opencode_go_usage_request("fixture"), (200, {}))
            find.assert_called_once_with((curl,))
            self.assertEqual(run.call_args.args[0][0], curl)
            self.assertEqual(run.call_args.kwargs["env"], {"SystemRoot": str(system_dir.parent)})

    def test_provider_http_does_not_follow_redirects_with_credentials(self):
        leaked = []

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path == "/start":
                    self.send_response(302)
                    self.send_header("Location", "/leak")
                    self.end_headers()
                    self.wfile.write(b"{}")
                    return
                leaked.append(self.headers.get("Authorization"))
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b"{}")

            def log_message(self, _format, *_args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)

        with self.assertRaises(RuntimeError):
            USAGE._provider_json_request(
                f"http://127.0.0.1:{server.server_port}/start",
                headers={"Authorization": "Bearer secret"},
            )
        self.assertEqual(USAGE._provider_json_request(
            f"http://127.0.0.1:{server.server_port}/start",
            headers={"Authorization": "Bearer secret"}, include_http_status=True), (302, {}))
        self.assertEqual(leaked, [])

    def test_cursor_protected_login_returns_status_only_without_auth_or_stale_data(self):
        with tempfile.TemporaryDirectory() as tmp, \
             mock.patch.object(USAGE, "_cursor_app_auth_paths", return_value=[str(Path(tmp, "state.vscdb"))]), \
             mock.patch.object(USAGE, "_provider_config_string", return_value=None), \
             mock.patch.object(USAGE, "_decode_jwt_claims") as decode, \
             mock.patch.object(USAGE, "_provider_json_request") as request, \
             mock.patch.object(USAGE, "_cached_cursor_quota") as read_cache, \
             mock.patch.object(USAGE, "_provider_credential_marker") as marker, \
             mock.patch.object(USAGE, "_provider_quota_enabled", return_value=True):
            db = Path(tmp, "state.vscdb")
            with closing(sqlite3.connect(db)) as connection:
                connection.execute("CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT)")
                self.assertEqual(USAGE.scan_cursor_quota(), {})
                for token in ("cursor-safe-storage:v1:private.fixture.never-display",
                              b"cursor-safe-storage:v1:private"):
                    connection.execute("INSERT OR REPLACE INTO ItemTable VALUES (?, ?)",
                                       ("cursorAuth/accessToken", token))
                    connection.commit()
                    self.assertIsNone(USAGE._cursor_app_session(str(db)))
                    self.assertEqual(USAGE.scan_cursor_quota(), {"available": False, "status": "protected_login"})
            for action in (decode, request, read_cache, marker):
                action.assert_not_called()

    def test_cursor_safe_storage_token_decrypts_with_keychain_passphrase(self):
        # Fixture encrypted the Chromium safe-storage way: PBKDF2-HMAC-SHA1
        # ("fixture-password", "saltysalt", 1003) + AES-128-CBC, IV of
        # spaces, "v10" prefix, base64 after the cursor-safe-storage marker.
        sealed = ("cursor-safe-storage:v1:djEwGvO7qXPZE1LCaJgckb2Nt1AwkH7FvqgElhmimyLi2MGg4OyTeEikZFwGz2Bpx+jeG0oIQ6aka16wPqP11IWcRmq2uO/aWQ/1O7v61zH4dU9MGB8AvvDBT330d/dXLa1thbjYidARi1gua1oUTq1IGsX7uauZu8mGPM+jz9qL1vzV3xz91AjohNyHHqPPnElQ")
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp, "state.vscdb")
            with closing(sqlite3.connect(db)) as connection:
                connection.execute("CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT)")
                connection.execute(
                    "INSERT INTO ItemTable VALUES (?, ?)",
                    ("cursorAuth/accessToken", sealed))
                connection.commit()
            with mock.patch.object(USAGE, "sys", platform="darwin"), \
                 mock.patch.object(USAGE, "_cursor_safe_storage_password",
                                   return_value=b"fixture-password") as password, \
                 mock.patch.object(USAGE, "_provider_quota_recent_attempt_result",
                                   return_value=None):
                session = USAGE._cursor_app_session(str(db), now_epoch=1_800_000_000)
        self.assertEqual(session["account"], "cursor@example.com")
        self.assertIn("WorkosCursorSessionToken=cursor-user%3A%3A", session["cookie"])
        password.assert_called_once_with("Cursor Key")

    def test_cursor_safe_storage_denied_keychain_keeps_protected_status_and_cools_down(self):
        sealed = ("cursor-safe-storage:v1:djEwGvO7qXPZE1LCaJgckb2Nt1AwkH7FvqgElhmimyLi2MGg4OyTeEikZFwGz2Bpx+jeG0oIQ6aka16wPqP11IWcRmq2uO/aWQ/1O7v61zH4dU9MGB8AvvDBT330d/dXLa1thbjYidARi1gua1oUTq1IGsX7uauZu8mGPM+jz9qL1vzV3xz91AjohNyHHqPPnElQ")
        unavailable = {}
        with mock.patch.object(USAGE, "sys", platform="darwin"), \
             mock.patch.object(USAGE, "_cursor_safe_storage_password",
                               return_value=None) as password, \
             mock.patch.object(USAGE, "_provider_quota_recent_attempt_result",
                               return_value=None), \
             mock.patch.object(USAGE, "_save_provider_quota_attempt") as save_attempt:
            self.assertIsNone(USAGE._decrypt_cursor_safe_storage(sealed))
        self.assertEqual([call.args[0] for call in password.call_args_list],
                         ["Cursor Key", "Cursor"])
        save_attempt.assert_called_once()
        self.assertEqual(save_attempt.call_args.args[0], "cursor-safe-storage")

    def test_cursor_quota_disabled_does_not_check_login_format(self):
        with mock.patch.object(USAGE, "_provider_quota_enabled", return_value=False), \
             mock.patch.object(USAGE, "_cursor_app_session") as session:
            self.assertEqual(USAGE.scan_cursor_quota(), {})
        session.assert_not_called()

    def test_cursor_reads_app_auth_and_maps_usage_summary(self):
        token = _jwt({
            "sub": "auth0|cursor-user",
            "email": "cursor@example.com",
            "exp": 4_000_000_000,
        })
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp, "state.vscdb")
            connection = sqlite3.connect(db_path)
            connection.execute("CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT)")
            connection.execute(
                "INSERT INTO ItemTable (key, value) VALUES (?, ?)",
                ("cursorAuth/accessToken", token),
            )
            connection.commit()
            connection.close()

            session = USAGE._cursor_app_session(str(db_path), now_epoch=1_800_000_000)

        self.assertEqual(session["account"], "cursor@example.com")
        self.assertIn("WorkosCursorSessionToken=cursor-user%3A%3A", session["cookie"])
        summary = {
            "billingCycleStart": "2026-08-01T00:00:00Z",
            "billingCycleEnd": "2026-09-01T00:00:00Z",
            "membershipType": "pro",
            "individualUsage": {
                "plan": {
                    "used": 388,
                    "limit": 2000,
                    "totalPercentUsed": 19.4,
                    "autoPercentUsed": 12.5,
                    "apiPercentUsed": 7.5,
                },
                "onDemand": {"enabled": True, "used": 450, "limit": 1000},
            },
        }
        quota = USAGE._normalize_cursor_quota(summary, identity=session, updated=1_800_000_000)

        self.assertTrue(quota["available"])
        self.assertEqual(quota["plan"], "Pro")
        self.assertEqual([row["title"] for row in quota["windows"]], ["Grok / Composer", "第三方模型"])
        self.assertEqual([row["id"] for row in quota["windows"]], ["cursor-auto", "cursor-api"])
        self.assertEqual([row["used_pct"] for row in quota["windows"]], [12.5, 7.5])
        self.assertEqual(quota["windows"][0]["reset"], 1_788_220_800)
        self.assertEqual(quota["details"][0]["value"], "$3.88 / $20.00")
        self.assertEqual(quota["details"][1]["value"], "$4.50 / $10.00")
        self.assertIsNone(quota["windows"][1]["detail"])

    def test_build_shared_week_requires_explicit_same_session_flag_and_valid_meter(self):
        summary = {"membershipType": "ultra", "billingCycleEnd": 1_900_000_000,
                   "individualUsage": {"plan": {"autoPercentUsed": 2, "apiPercentUsed": 90},
                                       "onDemand": {"limit": 1000, "used": 500}}}
        status = {"isUnified": True, "hasNonZeroIncludedLimit": True, "usagePercent": 30.6,
                  "currentPeriodStart": "1800000000000", "nextResetTimestampUtc": 1_800_604_800,
                  "cursorPlanName": "Grok Build Premium"}
        legacy = {"gpt-4": {"numRequests": 9, "maxRequestUsage": 10}}
        def read(**updates):
            return USAGE._normalize_cursor_quota(
                summary, sand_usage={**status, **updates}, request_usage=legacy, updated=1_800_000_100)

        q = read()
        self.assertEqual(q["plan"], "Premium")
        self.assertEqual(q["details"], [])
        self.assertEqual(len(q["windows"]), 1)
        window = q["windows"][0]
        self.assertEqual((window["title"], window["used_pct"], window["reset"], window["window_minutes"]),
                         ("共享周剩余", 30.6, 1_800_604_800, 10080))
        self.assertEqual(read(usagePercent=0)["windows"][0]["used_pct"], 0)
        for invalid in ({"usagePercent": None}, {"usagePercent": -1}, {"usagePercent": 105},
                        {"nextResetTimestampUtc": 1_900_000_000}, {"includedLimitZero": True},
                        {"hasNonZeroIncludedLimit": False}):
            value = read(**invalid)["windows"][0]
            self.assertFalse(value["usage_known"])
            self.assertIsNone(value["used_pct"])
        # No migration by matching a plan name or reset timestamp.
        for flag in (False, None, "true", 1):
            self.assertEqual(read(isUnified=flag)["windows"][0]["used_pct"], 90)

    def test_build_legacy_aggregate_needs_actual_usage_not_just_a_limit(self):
        for plan, expected in [({"used": 250, "limit": 1000}, 25), ({"totalPercentUsed": 0}, 0)]:
            quota = USAGE._normalize_cursor_quota({"individualUsage": {"plan": plan}})
            self.assertEqual(quota["windows"][0]["used_pct"], expected)
        quota = USAGE._normalize_cursor_quota({"individualUsage": {"plan": {"limit": 1000}}})
        self.assertEqual(quota["windows"], [])
        self.assertEqual(quota["details"], [])
        quota = USAGE._normalize_cursor_quota({"individualUsage": {"plan": {"limit": 1000, "totalPercentUsed": 2}}})
        self.assertEqual(quota["details"][0]["value"], "$0.20 / $10.00")

    def test_build_keeps_desktop_and_terminal_events_out_of_bot_usage_and_vice_versa(self):
        now = int(datetime.now().timestamp() * 1000)
        def event(client, key=None):
            return {"timestamp": now, "model": "grok-4.7", "clientType": client, "usageEventId": key,
                    "tokenUsage": {"inputTokens": 10, "outputTokens": 2, "cacheWriteTokens": 1}}
        events = [event("cursor", "desktop"), event("cli", "terminal"), event("cli", "terminal"),
                  event("SAND", "bot"), event(None), event(None)]
        build = USAGE._normalize_cursor_usage_events(events)["ranges"]["today"]
        self.assertEqual((build["requests"], build["tokens"], build["cw"]), (4, 52, 4))
        self.assertEqual(build["models"][0]["requests"], 4)
        bot = USAGE._grok_bot_usage_from_bridge({"usageFetched": True, "usageEventsDisplay": events[:4]})
        self.assertEqual(bot["ranges"]["today"]["tokens"], 13)
        self.assertNotIn("requests", bot["ranges"]["today"]["models"][0])

    def test_build_legacy_day_excludes_partial_model_counts(self):
        current = datetime.now().date()
        days = {
            current.isoformat(): {"tokens": 20, "requests": 1, "models": {
                "grok-4.7": {"tokens": 20, "requests": 1}}},
            (current - timedelta(days=1)).isoformat(): {"tokens": 15, "requests": 1, "models": {
                "grok-4.7": {"tokens": 15}}},
        }
        ranges = USAGE._provider_usage_from_days(days)["ranges"]
        self.assertEqual(ranges["today"]["models"][0]["requests"], 1)
        self.assertNotIn("requests", ranges["all"]["models"][0])

    def test_build_refresh_leaves_native_bot_cache_alone_even_with_unified_plan(self):
        def request(url, **kwargs):
            self.assertTrue(url.startswith("https://cursor.com/api/"))
            if url.endswith("/usage-summary"):
                return {"membershipType": "free"}
            if url.endswith("/get-sand-usage-status"):
                return {"isUnified": True, "usagePercent": 42, "nextResetTimestampUtc": 2_000_000_000}
            if url.endswith("/get-filtered-usage-events"):
                return {"usageEventsDisplay": []}
            return {}
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            native = {"available": True, "source": "grok-bot-api", "plan": "Native Bot"}
            USAGE._save_provider_quota_cache("grok_bot", "native-marker", native)
            with mock.patch.object(USAGE, "_provider_json_request", side_effect=request) as calls:
                quota = USAGE.fetch_cursor_quota({"marker": "desktop", "cookie": "test", "subject": "123"})
            self.assertEqual(quota["windows"][0]["used_pct"], 42)
            self.assertEqual([c.args[0].rsplit("/", 1)[-1] for c in calls.call_args_list],
                             ["get-sand-usage-status", "me", "get-filtered-usage-events"])
            self.assertEqual(USAGE._cached_provider_quota("grok_bot", "native-marker", 300), native)

    def test_build_incomplete_usage_page_preserves_only_same_login_history(self):
        event = {"timestamp": int(datetime.now().timestamp() * 1000), "tokenUsage": {"inputTokens": 10}}
        session = {"marker": "account-a", "cookie": "test"}
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_provider_json_request", return_value={"membershipType": "pro"}), \
                    mock.patch.object(USAGE, "_fetch_cursor_usage_events",
                                      side_effect=[[event], ValueError(), ValueError()]):
                fresh = USAGE.fetch_cursor_quota(session)
                stale = USAGE.fetch_cursor_quota(session, force=True)
                other = USAGE.fetch_cursor_quota(dict(session, marker="account-b"))
            self.assertEqual(stale["usage_fetch"]["status"], "unavailable")
            self.assertEqual(stale["usage"]["ranges"]["today"]["tokens"], 10)
            self.assertEqual(stale["usage_updated"], fresh["updated"])
            self.assertNotIn("usage", other)

    def test_build_cached_usage_rolls_over_at_midnight_without_extending_age(self):
        class Clock(datetime):
            @classmethod
            def now(cls, tz=None):
                return cls(2027, 1, 1, 0, 1).astimezone(tz)
        now = int(Clock.now().timestamp())
        old = {"updated": now, "usage_updated": now - 100,
               "usage": {"days": {"2026-12-31": {"tokens": 10}}}}
        with mock.patch.object(USAGE, "datetime", Clock), \
                mock.patch.object(USAGE, "_cached_provider_quota", return_value=old):
            ranges = USAGE._cached_cursor_quota("test", 300)["usage"]["ranges"]
            self.assertEqual(ranges["today"]["tokens"], 0)
            self.assertEqual(ranges["yesterday"]["tokens"], 10)
            self.assertEqual(ranges["all"]["tokens"], 0)
            self.assertEqual(ranges["all"]["coverage"], "本年")
            old["usage_updated"] = now - 3601
            self.assertNotIn("usage", USAGE._cached_cursor_quota("test", 300))

    def test_build_error_does_not_cancel_native_bot_refresh(self):
        with mock.patch.object(USAGE, "_provider_quota_enabled", side_effect=lambda p: p in ("cursor", "grok_bot")), \
                mock.patch.object(USAGE, "scan_grok_quota", return_value=None), \
                mock.patch.object(USAGE, "fetch_cursor_quota", side_effect=TimeoutError), \
                mock.patch.object(USAGE, "fetch_grok_bot_quota", return_value={"available": True}):
            errors = {}
            results = USAGE.scan_provider_quotas(errors)
        self.assertEqual(results["grok_bot"], {"available": True})
        self.assertEqual(set(errors), {"cursor_quota"})

    def test_cursor_total_spend_uses_percent_when_plan_used_is_allotment(self):
        quota = USAGE._normalize_cursor_quota({
            "membershipType": "pro_plus",
            "individualUsage": {
                "plan": {
                    "used": 7000,
                    "limit": 7000,
                    "totalPercentUsed": 8.365737,
                    "autoPercentUsed": 7.173333,
                    "apiPercentUsed": 24.0,
                },
            },
        })

        self.assertEqual([row["id"] for row in quota["windows"]], ["cursor-auto", "cursor-api"])
        self.assertIsNone(quota["windows"][1]["detail"])
        self.assertEqual(quota["details"][0]["value"], "$16.80 / $70.00")
        self.assertEqual([row["used_pct"] for row in quota["windows"]], [7.173333, 24.0])

    def test_cursor_legacy_request_quota_overrides_token_percent(self):
        summary = {
            "membershipType": "pro",
            "individualUsage": {
                "plan": {"used": 500, "limit": 1000, "totalPercentUsed": 50},
            },
        }
        legacy = {"gpt-4": {"numRequestsTotal": 240, "maxRequestUsage": 500}}
        quota = USAGE._normalize_cursor_quota(summary, request_usage=legacy)

        self.assertEqual(len(quota["windows"]), 1)
        self.assertEqual(quota["windows"][0]["used_pct"], 48.0)
        self.assertEqual(quota["windows"][0]["detail"], "240 / 500 requests")

    def test_cursor_fetch_uses_cookie_and_normalized_legacy_user_id(self):
        session = {
            "cookie": "WorkosCursorSessionToken=cursor-user%3A%3Atoken",
            "account": "cursor@example.com",
            "subject": "auth0|cursor-user",
            "user_id": "cursor-user",
            "marker": "cursor-marker",
        }
        requests = []

        def request(url, **kwargs):
            requests.append((url, kwargs))
            self.assertEqual(
                kwargs["headers"]["Cookie"],
                "WorkosCursorSessionToken=cursor-user%3A%3Atoken",
            )
            if url.endswith("/api/usage-summary"):
                return {
                    "membershipType": "pro",
                    "individualUsage": {"plan": {"used": 100, "limit": 1000}},
                }
            if url.endswith("/api/auth/me"):
                return {"sub": "auth0|cursor-user", "email": "cursor@example.com"}
            if "/api/usage?" in url:
                self.assertTrue(url.endswith("user=cursor-user"), url)
                return {"gpt-4": {"numRequestsTotal": 24, "maxRequestUsage": 100}}
            if url.endswith("/api/dashboard/get-filtered-usage-events"):
                self.assertEqual(kwargs["method"], "POST")
                return {"totalUsageEventsCount": 0, "usageEventsDisplay": []}
            self.assertEqual(kwargs["method"], "POST")
            self.assertEqual(kwargs["headers"]["Origin"], "https://cursor.com")
            return {"hasNonZeroIncludedLimit": False}

        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_provider_json_request", side_effect=request):
                quota = USAGE.fetch_cursor_quota(session)

        self.assertEqual(quota["windows"][0]["used_pct"], 24.0)
        self.assertEqual(len(requests), 5)
        self.assertEqual(quota["usage"]["ranges"]["today"]["tokens"], 0)

    def test_cursor_usage_events_map_tokens_cost_and_models(self):
        now = datetime.now().astimezone().replace(hour=12, minute=0, second=0, microsecond=0)
        events = [
            {
                "timestamp": str(int(now.timestamp() * 1000)),
                "model": "gpt-5.6-sol-medium",
                "tokenUsage": {
                    "inputTokens": 100, "outputTokens": 20,
                    "cacheReadTokens": 30, "cacheWriteTokens": 10,
                    "totalCents": 12.5,
                },
            },
            {
                "timestamp": int(now.timestamp() * 1000),
                "model": "gpt-5.6-sol-medium",
                "tokenUsage": {
                    "inputTokens": 40, "outputTokens": 5,
                    "cacheReadTokens": 0, "cacheWriteTokens": 0,
                    "totalCents": "2.5",
                },
            },
        ]

        usage = USAGE._normalize_cursor_usage_events(events, bounds=USAGE.range_bounds())
        today = usage["ranges"]["today"]

        self.assertEqual(today["tokens"], 205)
        self.assertEqual(today["in"], 140)
        self.assertEqual(today["out"], 25)
        self.assertEqual(today["cr"], 30)
        self.assertEqual(today["cw"], 10)
        self.assertEqual(today["requests"], 2)
        self.assertAlmostEqual(today["cost"], 0.15)
        self.assertEqual(today["models"][0]["name"], "GPT-5.6 Sol")
        self.assertEqual(today["models"][0]["tokens"], 205)
        self.assertEqual(today["models"][0]["requests"], 2)

    def test_zed_maps_limited_and_unlimited_prediction_plans(self):
        payload = {
            "user": {"id": 42, "github_login": "octocat", "name": "Octo Cat"},
            "plan": {
                "plan_v3": "zed_pro",
                "subscription_period": {
                    "started_at": "2026-08-01T00:00:00Z",
                    "ended_at": "2026-09-01T00:00:00Z",
                },
                "usage": {"edit_predictions": {"used": 12, "limit": {"limited": 50}}},
                "has_overdue_invoices": False,
            },
        }
        quota = USAGE._normalize_zed_quota(payload, updated=1_800_000_000)

        self.assertEqual(quota["plan"], "Zed Pro")
        self.assertEqual(quota["account"], "octocat")
        self.assertEqual(quota["windows"][0]["used_pct"], 24.0)
        self.assertEqual(quota["windows"][0]["detail"], "12 / 50 predictions")

        payload["plan"]["usage"]["edit_predictions"]["limit"] = "unlimited"
        unlimited = USAGE._normalize_zed_quota(payload)
        self.assertEqual(unlimited["windows"][0]["used_pct"], 0.0)
        self.assertEqual(unlimited["windows"][0]["detail"], "Unlimited")

    def test_zed_lists_plans_for_each_organization(self):
        payload = {
            "user": {"github_login": "octocat", "name": "Octo Cat"},
            "default_organization_id": 10,
            "organizations": [
                {"id": 10, "name": "Octo's Organization", "is_personal": True},
                {"id": 20, "name": "Zed VIP", "is_personal": False},
            ],
            "plans_by_organization": {
                "10": "zed_student",
                "20": "zed_vip",
            },
            "plan": {
                "plan_v3": "zed_student",
                "usage": {"edit_predictions": {"used": 2, "limit": {"limited": 10}}},
            },
        }

        quota = USAGE._normalize_zed_quota(payload)

        self.assertEqual(quota["plan"], "Zed Student + Zed VIP")
        self.assertEqual(quota["details"], [
            {"label": "账号", "value": "Octo Cat"},
            {
                "label": "Octo's Organization",
                "value": "Zed Student",
                "secondary": "当前组织",
            },
            {"label": "Zed VIP", "value": "Zed VIP"},
        ])
        self.assertEqual(quota["windows"][0]["used_pct"], 20.0)

    def test_zed_settings_reject_cross_origin_credentials(self):
        trusted = USAGE._zed_connection_settings({
            "credentials_url": "zed-preview-key",
            "server_url": "https://zed.dev",
        })
        self.assertEqual(trusted["service"], "zed-preview-key")
        self.assertEqual(trusted["api_url"], "https://cloud.zed.dev/client/users/me")
        self.assertIsNone(USAGE._zed_connection_settings({
            "credentials_url": "https://zed.dev",
            "server_url": "https://attacker.example.com",
        }))
        self.assertIsNone(USAGE._zed_connection_settings({
            "server_url": "http://localhost:3000",
        }))
        for server in ("https://example.org", "https://zed.dev.example.org", "https://zed.dev:444"):
            self.assertIsNone(USAGE._zed_connection_settings({"server_url": server}))
            self.assertIsNone(USAGE._zed_connection_settings({"server_url": server, "credentials_url": server}))
            self.assertIsNone(USAGE._zed_connection_settings({"credentials_url": server}))
        self.assertIsNone(USAGE._zed_connection_settings({"credentials_url": "unrelated-keychain-item"}))

    def test_zed_fetch_sends_native_authorization_header(self):
        payload = {
            "user": {"id": 42, "github_login": "octocat", "name": None},
            "plan": {
                "plan_v3": "zed_pro",
                "subscription_period": None,
                "usage": {"edit_predictions": {"used": 1, "limit": {"limited": 10}}},
                "has_overdue_invoices": False,
            },
        }

        def request(url, **kwargs):
            self.assertEqual(url, "https://cloud.zed.dev/client/users/me")
            self.assertEqual(kwargs["headers"]["Authorization"], "42 zed-token")
            self.assertEqual(kwargs["headers"]["User-Agent"], "Tokei/1.0")
            return payload

        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.dict(USAGE.os.environ, {
                "TOKEI_ZED_USER_ID": "42",
                "TOKEI_ZED_ACCESS_TOKEN": "zed-token",
            }), mock.patch.object(USAGE, "_load_zed_connection_settings", return_value={
                "service": "https://zed.dev",
                "api_url": "https://cloud.zed.dev/client/users/me",
            }), mock.patch.object(USAGE, "_provider_json_request", side_effect=request):
                quota = USAGE.fetch_zed_quota()

        self.assertEqual(quota["windows"][0]["used_pct"], 10.0)

    def test_sub2api_validates_url_and_maps_subscription_windows(self):
        self.assertEqual(
            USAGE._sub2api_usage_url("https://api.example.com", timezone_name="Asia/Taipei"),
            "https://api.example.com/v1/usage?days=30&timezone=Asia%2FTaipei",
        )
        self.assertEqual(
            USAGE._sub2api_usage_url("http://127.0.0.1:8080/v1", timezone_name="UTC"),
            "http://127.0.0.1:8080/v1/usage?days=30&timezone=UTC",
        )
        self.assertIsNone(USAGE._sub2api_usage_url("http://api.example.com"))
        self.assertIsNone(USAGE._sub2api_usage_url("https://user:pass@api.example.com"))

        quota = USAGE._normalize_sub2api_quota({
            "mode": "unrestricted",
            "isValid": True,
            "planName": "Claude Team",
            "balance": 42.5,
            "unit": "USD",
            "subscription": {
                "daily_usage_usd": 2,
                "weekly_usage_usd": 10,
                "monthly_usage_usd": 30,
                "daily_limit_usd": 10,
                "weekly_limit_usd": 40,
                "monthly_limit_usd": 100,
                "expires_at": "2026-09-01T00:00:00Z",
            },
            "usage": {
                "today": {"requests": 4, "total_tokens": 1200, "actual_cost": 1.25},
            },
        })

        self.assertEqual(quota["plan"], "Claude Team")
        self.assertEqual([row["used_pct"] for row in quota["windows"][:3]], [20.0, 25.0, 30.0])
        self.assertEqual(quota["details"][0]["value"], "$42.50")
        self.assertEqual(quota["details"][2]["value"], "1,200")
        self.assertEqual(quota["details"][2]["secondary"], "$1.25")

    def test_sub2api_fetch_sends_bearer_key_to_normalized_usage_url(self):
        def request(url, **kwargs):
            self.assertIn("/v1/usage?days=30&timezone=", url)
            self.assertEqual(kwargs["headers"]["Authorization"], "Bearer group-key")
            self.assertEqual(kwargs["timeout"], 15)
            return {"isValid": True, "balance": 5}

        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.dict(USAGE.os.environ, {
                "SUB2API_API_KEY": "group-key",
                "SUB2API_BASE_URL": "https://api.example.com",
            }), mock.patch.object(USAGE, "_provider_json_request", side_effect=request):
                quota = USAGE.fetch_sub2api_quota()

        self.assertEqual(quota["details"][0]["value"], "$5.00")

    def test_zai_maps_session_weekly_and_mcp_limits(self):
        payload = {
            "code": 200,
            "success": True,
            "data": {
                "planName": "Pro",
                "limits": [
                    {
                        "type": "TOKENS_LIMIT", "unit": 3, "number": 5,
                        "percentage": 25, "nextResetTime": 1_785_816_000_000,
                    },
                    {
                        "type": "TOKENS_LIMIT", "unit": 6, "number": 1,
                        "percentage": 9, "nextResetTime": 1_786_291_200_000,
                    },
                    {
                        "type": "TIME_LIMIT", "unit": 5, "number": 1,
                        "usage": 1000, "currentValue": 224, "remaining": 776,
                        "percentage": 22,
                        "usageDetails": [{"modelCode": "search-prime", "usage": 210}],
                    },
                ],
            },
        }
        quota = USAGE._normalize_zai_quota(payload, region="global", updated=1_800_000_000)

        self.assertEqual(quota["plan"], "Pro")
        self.assertEqual([row["used_pct"] for row in quota["windows"]], [25.0, 9.0, 22.4])
        self.assertEqual(quota["windows"][0]["window_minutes"], 300)
        self.assertEqual(quota["windows"][1]["window_minutes"], 10080)
        self.assertEqual(quota["windows"][2]["title"], "MCP")
        self.assertEqual(quota["details"][-1]["value"], "210")

    def test_zai_team_url_replaces_existing_type_parameter(self):
        self.assertEqual(
            USAGE._zai_quota_url(
                "https://api.z.ai/api/monitor/usage/quota/limit?keep=1&type=9",
                scope="team",
            ),
            "https://api.z.ai/api/monitor/usage/quota/limit?keep=1&type=2",
        )

    def test_zai_team_fetch_sends_scope_headers_and_type(self):
        requests = []

        def request(url, **kwargs):
            requests.append(url)
            self.assertEqual(kwargs["headers"]["Authorization"], "Bearer zai-key")
            self.assertEqual(kwargs["headers"]["Bigmodel-Organization"], "org")
            self.assertEqual(kwargs["headers"]["Bigmodel-Project"], "project")
            if "/api/monitor/usage/model-usage?" in url:
                self.assertIn("type=3", url)
                return {
                    "code": 200, "success": True,
                    "data": {"x_time": [], "modelDataList": []},
                }
            self.assertTrue(url.endswith("/api/monitor/usage/quota/limit?type=2"), url)
            return {
                "code": 200,
                "success": True,
                "data": {"limits": [
                    {"type": "TOKENS_LIMIT", "unit": 3, "number": 5, "percentage": 25},
                ]},
            }

        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.dict(USAGE.os.environ, {
                "Z_AI_API_KEY": "zai-key",
                "Z_AI_REGION": "global",
                "Z_AI_USAGE_SCOPE": "team",
                "Z_AI_ORGANIZATION": "org",
                "Z_AI_PROJECT": "project",
            }), mock.patch.object(USAGE, "_provider_json_request", side_effect=request):
                quota = USAGE.fetch_zai_quota()

        self.assertEqual(quota["windows"][0]["used_pct"], 25.0)
        self.assertEqual(len(requests), 2)
        self.assertEqual(quota["usage"]["ranges"]["month"]["tokens"], 0)

    def test_zai_model_usage_maps_daily_ranges_and_models(self):
        today = datetime.now().astimezone().replace(hour=8, minute=0, second=0, microsecond=0)
        yesterday = today - timedelta(days=1)
        payload = {
            "code": 200,
            "success": True,
            "data": {
                "x_time": [today.strftime("%Y-%m-%d %H:%M"),
                           yesterday.strftime("%Y-%m-%d %H:%M")],
                "modelDataList": [
                    {"modelName": "glm-5.3", "tokensUsage": [100, 50]},
                    {"modelName": "glm-4.7", "tokensUsage": [20, None]},
                ],
            },
        }

        usage = USAGE._normalize_zai_model_usage(payload, bounds=USAGE.range_bounds())

        self.assertEqual(usage["ranges"]["today"]["tokens"], 120)
        self.assertEqual(usage["ranges"]["yesterday"]["tokens"], 50)
        self.assertEqual(usage["ranges"]["all"]["tokens"], 170)
        self.assertEqual(usage["ranges"]["year"]["coverage"], "近30天")
        self.assertEqual(usage["ranges"]["today"]["models"][0], {
            "name": "Glm 5.3", "tokens": 100, "in": 0, "out": 0,
            "cr": 0, "cw": 0, "reason": 0, "cost": 0.0,
        })

    def test_antigravity_parses_process_and_quota_summary(self):
        output = """
        123 /Applications/Antigravity.app/Contents/Resources/language_server_macos_arm \
          --csrf_token language-token --app_data_dir antigravity \
          --extension_server_port 64123 --extension_server_csrf_token extension-token
        """
        processes = USAGE._antigravity_process_infos(output)
        self.assertEqual(processes[0]["pid"], 123)
        self.assertEqual(processes[0]["csrf_token"], "language-token")
        self.assertEqual(processes[0]["extension_port"], 64123)

        quota = USAGE._normalize_antigravity_quota_summary({
            "response": {
                "groups": [
                    {
                        "displayName": "Gemini Models",
                        "buckets": [
                            {
                                "bucketId": "gemini-weekly",
                                "displayName": "Weekly Limit",
                                "remaining": {"remainingFraction": 0.82},
                                "resetTime": "2026-09-01T00:00:00Z",
                            },
                            {
                                "bucketId": "gemini-5h",
                                "displayName": "Five Hour Limit",
                                "remaining": {"case": "remainingFraction", "value": 0.91},
                            },
                        ],
                    },
                    {
                        "displayName": "Claude and GPT models",
                        "buckets": [
                            {
                                "bucketId": "3p-weekly",
                                "displayName": "Weekly Limit",
                                "remaining": {"remainingFraction": 0.64},
                            },
                            {
                                "bucketId": "3p-5h",
                                "displayName": "Five Hour Limit",
                                "remaining": {"remainingFraction": 0.73},
                            },
                        ],
                    },
                ],
            },
        }, updated=1_800_000_000)

        self.assertEqual(
            [row["title"] for row in quota["windows"]],
            ["Gemini 周", "Gemini 5h", "Claude/GPT 周", "Claude/GPT 5h"],
        )
        self.assertEqual([row["used_pct"] for row in quota["windows"]], [18.0, 9.0, 36.0, 27.0])
        self.assertEqual(quota["windows"][0]["window_minutes"], 10080)
        self.assertEqual(quota["windows"][1]["window_minutes"], 300)

    def test_antigravity_cli_match_ignores_arguments_and_directories(self):
        output = "\n".join((
            "11 node /srv/host/main.js serve --agy /Users/tester/.local/bin/agy",
            "12 python3 /Users/tester/.gemini/antigravity-cli/brain/run/script.py",
            '13 python3 -c "import time; time.sleep(300)" --bin /usr/local/bin/agy',
            '14 "C:\\Program Files\\nodejs\\node.exe" serve --agy C:\\tools\\agy.exe',
            "15 /opt/antigravity-cli/helper --watch",
            "16 /usr/bin/tail -f /tmp/agy",
            "17 vim agy",
        ))
        self.assertEqual(USAGE._antigravity_process_infos(output), [])

    def test_antigravity_cli_match_accepts_executable_forms(self):
        for command in (
                "agy", "agy --resume", "/Users/tester/.local/bin/agy",
                "/usr/local/bin/antigravity-cli chat", "/usr/local/bin/antigravity_cli",
                "/Users/tester/.gemini/antigravity-cli/bin/agy --resume",
                "C:\\tools\\AGY.EXE chat",
                '"C:\\Users\\Test User\\bin\\agy.exe" --resume'):
            with self.subTest(command=command):
                processes = USAGE._antigravity_process_infos("21 " + command)
                self.assertEqual([(p["pid"], p["kind"]) for p in processes], [(21, "cli")])

    def test_antigravity_cli_match_checks_unquoted_path_with_spaces_by_pid(self):
        path = "/Users/tester/Library/Application Support/Tool/bin/agy"
        ide = "/Applications/Antigravity IDE.app/Contents/Resources/bin/language_server"
        output = (f"31 {path} --resume\n32 /usr/bin/python3 /tmp/agy\n"
                  f"33 {ide} --csrf_token fake\n34 /bin/tool relative/bin/agy")
        with mock.patch.object(USAGE, "_antigravity_executable_path",
                               side_effect={31: path, 33: ide, 34: "/bin/tool"}.get), \
                mock.patch.object(USAGE.os.path, "isfile") as probe:
            processes = USAGE._antigravity_process_infos(output)
            probe.assert_not_called()
        self.assertEqual([(p["pid"], p["kind"]) for p in processes], [(31, "cli"), (33, "ide")])
        with mock.patch.object(USAGE, "_antigravity_executable_path", return_value=""):
            self.assertEqual(USAGE._antigravity_process_infos(output), [])

    def test_antigravity_cli_match_skips_unrelated_processes_before_discovery(self):
        output = "\n".join((
            '11 /usr/bin/python3 -c "demo" --bin=/usr/local/bin/agy',
            '12 /usr/bin/node /Applications/Antigravity.app/Contents/bin/language_server --csrf_token x',
            '13 "/opt/tools/agy"invalid',
            '14 /bin/tool --input ' + '/test/agy ' * 1000,
            '15 /usr/bin/node /Users/test/.gemini/antigravity-cli/brain',
        ))
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_IS_WINDOWS", False), \
                    mock.patch.object(USAGE.subprocess, "run", return_value=mock.Mock(stdout=output)), \
                    mock.patch.object(USAGE, "_antigravity_daemon_credentials", return_value=[]), \
                    mock.patch.object(USAGE, "_antigravity_executable_path") as path, \
                    mock.patch.object(USAGE, "_antigravity_proc_env") as env, \
                    mock.patch.object(USAGE, "_discover_antigravity_credentials") as discover, \
                    mock.patch.object(USAGE, "_antigravity_listening_ports") as ports:
                self.assertEqual(USAGE._antigravity_running_processes(), [])
                for probe in (path, env, discover, ports):
                    probe.assert_not_called()

    def test_antigravity_cli_match_windows_uses_process_name(self):
        output = (r'43 "agy.exe" C:\Program Files\Antigravity\agy.exe --resume' + "\n"
                  r'44 "node.exe" node --bin C:\tools\agy.exe')
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_IS_WINDOWS", True), \
                    mock.patch.object(USAGE, "_windows_powershell", return_value=output) as ps, \
                    mock.patch.object(USAGE, "_antigravity_daemon_credentials", return_value=[]), \
                    mock.patch.object(USAGE, "_discover_antigravity_credentials", return_value={}):
                processes = USAGE._antigravity_running_processes()
                self.assertIn("$_.Name -match", ps.call_args.args[0])
                self.assertEqual([(p["pid"], p["kind"]) for p in processes], [(43, "cli")])

    def test_antigravity_hub_process_without_argv_csrf_is_discovered(self):
        for executable in (
                "/Applications/Antigravity.app/Contents/Resources/bin/language_server",
                "/opt/antigravity/bin/language_server",
                '"C:\\Program Files\\Antigravity\\bin\\language_server.exe"'):
            with self.subTest(executable=executable):
                command = (f"123 {executable} --standalone --app_data_dir antigravity "
                           "--subclient_type hub --https_server_port 0")
                processes = USAGE._antigravity_process_infos(command)
                self.assertEqual([p["pid"] for p in processes], [123])
                self.assertEqual(processes[0]["kind"], "ide")
                self.assertEqual(processes[0]["csrf_token"], "")
                self.assertEqual(processes[0]["hub_https_port"], 0)
                self.assertEqual(USAGE._antigravity_process_infos(
                    command.replace("--standalone ", "")), [])
                self.assertEqual(USAGE._antigravity_process_infos(
                    command.replace("--https_server_port 0", "--https_server_port 70000")), [])

    def test_antigravity_hub_server_env_auth_reaches_quota_endpoint(self):
        output = ("123 /Applications/Antigravity.app/Contents/Resources/bin/language_server "
                  "--standalone --app_data_dir antigravity --subclient_type hub --https_server_port 0")
        summary = {"groups": [{"displayName": "Gemini Models", "buckets": [
            {"bucketId": "gemini-weekly", "remainingFraction": 0.82},
        ]}, {"displayName": "Claude and GPT models", "buckets": [
            {"bucketId": "3p-weekly", "remainingFraction": 0.36},
        ]}]}
        def request(url, **kwargs):
            self.assertEqual(kwargs["headers"]["X-Codeium-Csrf-Token"], "hub-token")
            self.assertTrue(url.startswith("https://127.0.0.1:63019/"))
            return summary if url.endswith("RetrieveUserQuotaSummary") else {}

        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {
                "ANTIGRAVITY_CSRF_TOKEN": "unrelated-cli-token",
                "ANTIGRAVITY_LS_ADDRESS": "127.0.0.1:63022",
        }):
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_IS_WINDOWS", False), \
                    mock.patch.object(USAGE.subprocess, "run", return_value=mock.Mock(stdout=output)), \
                    mock.patch.object(USAGE, "_antigravity_daemon_credentials", return_value=[]), \
                    mock.patch.object(USAGE, "_antigravity_proc_env", return_value={
                        "ANTIGRAVITY_SERVER_CSRF_TOKEN": "hub-token",
                        "ANTIGRAVITY_CSRF_TOKEN": "inherited-cli-token",
                    }) as proc_env, \
                    mock.patch.object(USAGE, "_discover_antigravity_credentials") as legacy, \
                    mock.patch.object(USAGE, "_antigravity_listening_ports", return_value=[63019]), \
                    mock.patch.object(USAGE, "_provider_json_request", side_effect=request) as http:
                quota = USAGE.fetch_antigravity_quota()
            proc_env.assert_called_once_with(123)
            legacy.assert_not_called()
            self.assertTrue(quota["available"])
            self.assertEqual(quota["windows"][0]["used_pct"], 18.0)
            self.assertEqual(quota["windows"][2]["used_pct"], 64.0)
            self.assertNotIn("hub-token", Path(USAGE.PROVIDER_QUOTA_CACHE).read_text())
            self.assertNotIn("hub-token", Path(USAGE.ANTIGRAVITY_CREDENTIALS_CACHE).read_text())
            self.assertEqual(http.call_count, 2)

    def test_antigravity_only_extends_a_cold_single_hub_summary(self):
        now = int(USAGE._time.time())
        hub = {"pid": 123, "csrf_token": "fixture", "daemon_hub_endpoints": [("http", 63019)]}
        summary = {"groups": [{"displayName": "Gemini Models", "buckets": [
            {"bucketId": "gemini-weekly", "remainingFraction": 0.99}]}]}
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_provider_json_request",
                                   side_effect=[{}, summary, {}, {}, summary, {}, summary]) as request:
                first, error = USAGE._antigravity_instance_quota(hub, {}, {}, now)
                self.assertIsNone(error)
                self.assertEqual(first["quota"]["windows"][0]["used_pct"], 1.0)
                saved = {first["marker"]: first}
                USAGE._antigravity_instance_quota(hub, saved, {}, now + 1)
                USAGE._antigravity_instance_quota(hub, saved, {}, now + USAGE._PROVIDER_QUOTA_TTL + 1)
                hub["daemon_hub_endpoints"].append(("https", 63020))
                USAGE._antigravity_instance_quota(hub, {}, {}, now)
            self.assertEqual([call.kwargs["timeout"] for call in request.call_args_list],
                             [2, 4, 2, 2, 2, 2, 2])

    def test_antigravity_hub_requires_credentials_and_its_own_listening_port(self):
        hub = {"pid": 123, "hub_https_port": 63019, "ports": [63019, 63020]}
        self.assertEqual(USAGE._antigravity_endpoints(hub), [])
        hub["csrf_token"] = "hub-token"
        self.assertEqual(USAGE._antigravity_endpoints(hub), [("https", 63019, "hub-token", True)])
        hub["ports"] = [63020]
        self.assertEqual(USAGE._antigravity_endpoints(hub), [])

    def test_antigravity_flat_quota_summary_matches_live_response(self):
        quota = USAGE._normalize_antigravity_quota_summary({
            "response": {"groups": [
                {"displayName": "Gemini Models", "buckets": [
                    {"bucketId": "gemini-weekly", "remainingFraction": 0.9921567,
                     "description": "You have used some of your weekly limit.",
                     "resetTime": "2026-09-27T00:57:44Z"},
                    {"bucketId": "gemini-5h", "remainingFraction": 0.9899,
                     "description": "You have used some of your 5-hour limit."},
                ]},
                {"displayName": "Claude and GPT models", "buckets": [
                    {"bucketId": "3p-weekly", "remainingFraction": 1},
                    {"bucketId": "3p-5h", "remainingFraction": 1},
                ]},
            ]},
        })

        rows = quota["windows"]
        self.assertEqual([row["used_pct"] for row in rows], [0.78433, 1.01, 0.0, 0.0])
        self.assertTrue(all(row["usage_known"] for row in rows))
        self.assertTrue(all(row["detail"] is None for row in rows))
        self.assertIsNotNone(rows[0]["reset"])

    def test_antigravity_remaining_distinguishes_zero_full_and_unknown(self):
        for fields, used in [
            ({"remainingFraction": 0}, 100.0),
            ({"remainingFraction": 1}, 0.0),
            ({"remainingFraction": 0, "remaining": {"remainingFraction": 1}}, 100.0),
            ({"remaining": {"remainingFraction": 0}}, 100.0),
            ({"remaining": {"case": "remainingFraction", "value": 1}}, 0.0),
            ({}, None),
            ({"remainingFraction": None}, None),
            ({"remainingFraction": "invalid"}, None),
        ]:
            with self.subTest(fields=fields):
                quota = USAGE._normalize_antigravity_quota_summary({"groups": [{
                    "displayName": "Gemini Models",
                    "buckets": [{"bucketId": "gemini-5h", "description": "Quota status",
                                 **fields}],
                }]})
                row = quota["windows"][1]
                self.assertEqual(row["used_pct"], used)
                self.assertEqual(row["usage_known"], used is not None)
                self.assertEqual(row["detail"], "暂时无法读取" if used is None else None)

    def test_antigravity_refreshes_quota_cached_by_old_parser(self):
        process = {"pid": 123, "csrf_token": "local-token"}
        endpoints = [("https", 64123, "local-token", True)]
        summary = {"groups": [{"displayName": "Gemini Models", "buckets": [
            {"bucketId": "gemini-5h", "remainingFraction": 1},
        ]}]}
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            old_marker = USAGE._provider_credential_marker(
                "antigravity", "quota-summary-v2", process["pid"], process["csrf_token"], endpoints)
            USAGE._save_provider_quota_cache("antigravity", old_marker, {
                "available": True, "windows": [{"usage_known": False, "used_pct": None}],
            })
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[process]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=endpoints), \
                    mock.patch.object(USAGE, "_antigravity_request", side_effect=[{}, summary, {}]) as request:
                quota = USAGE.fetch_antigravity_quota()
                self.assertEqual(quota["windows"][1]["used_pct"], 0.0)
                self.assertTrue(quota["windows"][1]["usage_known"])
                self.assertEqual(request.call_count, 2)
                self.assertEqual(USAGE.fetch_antigravity_quota(), quota)
                self.assertEqual(request.call_count, 3)
                self.assertTrue(request.call_args.args[1].endswith("/GetUserStatus"))

    def test_antigravity_only_keeps_four_official_shared_windows(self):
        quota = USAGE._normalize_antigravity_quota_summary({"groups": [
            {"displayName": "Gemini Models", "buckets": [
                {"bucketId": "opaque-id", "window": "weekly", "remainingFraction": 1},
                {"bucketId": "gemini-weekly-duplicate", "remainingFraction": 0.2},
                {"bucketId": "gemini-daily", "remainingFraction": 0.5},
                {"bucketId": "gemini-5h", "remainingFraction": 0.9},
            ]},
            {"displayName": "Other Models", "buckets": [
                {"bucketId": "other-weekly", "remainingFraction": 0.4},
            ]},
        ]})
        self.assertEqual([row["title"] for row in quota["windows"]],
                         ["Gemini 周", "Gemini 5h", "Claude/GPT 周", "Claude/GPT 5h"])
        self.assertEqual([row["used_pct"] for row in quota["windows"]], [0.0, 10.0, None, None])
        self.assertFalse(quota["windows"][2]["usage_known"])

    def test_antigravity_argon_weekly_is_separate_from_shared_gemini(self):
        quota = USAGE._normalize_antigravity_quota_summary({"groups": [
            {"displayName": "Gemini 4 Argon", "buckets": [
                {"bucketId": "gemini-argon-wtu-weekly", "window": "weekly",
                 "remainingFraction": 0, "resetTime": "2027-01-15T00:00:00Z"},
            ]},
            {"displayName": "Gemini Models", "buckets": [
                {"bucketId": "gemini-weekly", "remainingFraction": 0.9},
                {"bucketId": "gemini-5h", "remainingFraction": 0.8},
            ]},
        ]})
        rows = quota["windows"]
        self.assertEqual(len(rows), 5)
        self.assertEqual([row["used_pct"] for row in rows[:2]], [10.0, 20.0])
        self.assertEqual(rows[-1]["id"], "antigravity-gemini-argon-weekly")
        self.assertEqual(rows[-1]["title"], "Gemini 4 Argon 周")
        self.assertEqual(rows[-1]["used_pct"], 100.0)
        self.assertTrue(rows[-1]["usage_known"])
        self.assertEqual(rows[-1]["window_minutes"], 10080)
        self.assertIsNotNone(rows[-1]["reset"])

    def test_antigravity_argon_exhaustion_does_not_slow_other_model_queries(self):
        now = 1_800_000_000
        quota = USAGE._normalize_antigravity_quota_summary({"groups": [
            {"displayName": "Gemini Models", "buckets": [
                {"bucketId": "gemini-weekly", "remainingFraction": 0.9},
                {"bucketId": "gemini-5h", "remainingFraction": 0.8},
            ]},
            {"displayName": "Gemini 4 Argon", "buckets": [
                {"bucketId": "gemini-argon-wtu-weekly", "window": "weekly",
                 "remainingFraction": 0, "resetTime": now + 86400},
            ]},
        ]})
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            USAGE._save_provider_quota_cache("antigravity", "argon-fixture", quota,
                                            fetched_at=now - 500)
            self.assertIsNone(USAGE._cached_provider_quota(
                "antigravity", "argon-fixture", max_age=60, now_epoch=now))
            self.assertIsNone(USAGE._latest_cached_provider_quota(
                "antigravity", max_age=60, now_epoch=now))

    def test_antigravity_argon_preserves_unknown_full_and_disabled_states(self):
        for fields, expected in [
            ({"remainingFraction": 1}, 0.0),
            ({"remaining": {"remainingFraction": 0.25}}, 75.0),
            ({}, None),
            ({"remainingFraction": "invalid"}, None),
        ]:
            with self.subTest(fields=fields):
                quota = USAGE._normalize_antigravity_quota_summary({"groups": [
                    {"displayName": "Gemini 4 Argon", "buckets": [
                        {"bucketId": "gemini-argon-wtu-weekly", **fields},
                    ]},
                ]})
                row = quota["windows"][-1]
                self.assertEqual(row["used_pct"], expected)
                self.assertEqual(row["usage_known"], expected is not None)
                self.assertEqual(row["scope"], "model")
                self.assertTrue(all(r["used_pct"] is None for r in quota["windows"][:4]))
        quota = USAGE._normalize_antigravity_quota_summary({"groups": [
            {"displayName": "Gemini Models", "buckets": [
                {"bucketId": "gemini-weekly", "remainingFraction": 1},
            ]},
            {"displayName": "Gemini 4 Argon", "buckets": [
                {"bucketId": "gemini-argon-wtu-weekly", "disabled": True,
                 "remainingFraction": 0},
            ]},
        ]})
        self.assertEqual(len(quota["windows"]), 4)

    def test_antigravity_argon_refreshes_cached_four_window_summary(self):
        process = {"pid": 123, "csrf_token": "local-token"}
        endpoints = [("https", 64123, "local-token", True)]
        summary = {"groups": [{"displayName": "Gemini 4 Argon", "buckets": [
            {"bucketId": "gemini-argon-wtu-weekly", "window": "weekly",
             "remainingFraction": 1},
        ]}]}
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            marker = USAGE._provider_credential_marker(
                "antigravity", "quota-summary-v3", process["pid"], process["csrf_token"], endpoints)
            USAGE._save_provider_quota_cache("antigravity", marker, {
                "available": True, "windows": [{"id": "antigravity-gemini-weekly"}],
            })
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[process]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=endpoints), \
                    mock.patch.object(USAGE, "_antigravity_request", side_effect=[{}, summary]) as request:
                quota = USAGE.fetch_antigravity_quota()
        self.assertEqual(quota["windows"][-1]["id"], "antigravity-gemini-argon-weekly")
        self.assertEqual(quota["windows"][-1]["used_pct"], 0.0)
        self.assertEqual(request.call_count, 2)

    def test_antigravity_summary_failure_keeps_stale_groups_not_model_rows(self):
        process = {"pid": 123, "csrf_token": "local-token"}
        endpoints = [("https", 64123, "local-token", True)]
        summary = {"groups": [{"displayName": "Gemini Models", "buckets": [
            {"bucketId": "gemini-weekly", "remainingFraction": 1},
            {"bucketId": "gemini-5h", "remainingFraction": 0.98},
        ]}]}
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[process]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=endpoints):
                with mock.patch.object(USAGE, "_antigravity_request", side_effect=[{}, summary]):
                    fresh = USAGE.fetch_antigravity_quota()
                cache_path = Path(USAGE.PROVIDER_QUOTA_CACHE)
                cache = json.loads(cache_path.read_text())
                cache["providers"]["antigravity"]["quota"]["entries"][0]["quota"]["updated"] -= USAGE._PROVIDER_QUOTA_TTL + 1
                cache_path.write_text(json.dumps(cache))
                with mock.patch.object(USAGE, "_antigravity_request", side_effect=TimeoutError) as request:
                    stale = USAGE.fetch_antigravity_quota()
                self.assertTrue(stale["stale"])
                self.assertEqual(stale["windows"], fresh["windows"])
                self.assertEqual(len(stale["windows"]), 4)
                self.assertEqual(request.call_count, 1)
                self.assertTrue(request.call_args.args[1].endswith("/GetUserStatus"))

                cache_path.unlink()
                with mock.patch.object(USAGE, "_antigravity_request", side_effect=TimeoutError) as request:
                    with self.assertRaises(TimeoutError):
                        USAGE.fetch_antigravity_quota()
                self.assertEqual(request.call_count, 1)

    def test_antigravity_retries_after_cooldown_and_checks_identity_during_refresh(self):
        summary = {"groups": [{"displayName": "Gemini Models", "buckets": [
            {"bucketId": "gemini-5h", "remainingFraction": 0.5}]}]}
        first = {"userStatus": {"email": "a@example.test"}}
        second = {"userStatus": {"email": "b@example.test"}}
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[{"pid": 123}]), \
                 mock.patch.object(USAGE, "_antigravity_endpoints", return_value=[("http", 123, "", False)]), \
                 mock.patch.object(USAGE, "_antigravity_request", side_effect=[
                     first, summary, second, second, summary, second]) as request:
                with self.assertRaisesRegex(RuntimeError, "Account changed"):
                    USAGE.fetch_antigravity_quota()
                waiting = USAGE.fetch_antigravity_quota()
                self.assertFalse(waiting["available"])
                self.assertEqual(request.call_count, 3)
                cache_path = Path(USAGE.PROVIDER_QUOTA_CACHE)
                cache = json.loads(cache_path.read_text())
                bundle = cache["providers"]["antigravity"]["quota"]
                self.assertEqual(bundle["entries"], [])
                retry, = bundle["retries"].values()
                retry["after"] = 0
                cache_path.write_text(json.dumps(cache))
                recovered = USAGE.fetch_antigravity_quota()
                self.assertEqual([a["account"] for a in recovered["accounts"]], ["b@example.test"])
                self.assertFalse(recovered["stale"])

    def test_identity_is_rechecked_even_for_anonymous_cache_and_after_offline_ttl(self):
        accounts = iter([None, "One@example.test", "ONE@example.test", "Two@example.test", "two@example.test"])
        def request(endpoint, path, body, *, timeout=2):
            if path.endswith("GetUserStatus"):
                return {"userStatus": {"email": next(accounts)}}
            return {"groups": [{"displayName": "Gemini Models", "buckets": [
                {"bucketId": "gemini-5h", "remainingFraction": 0.75}]}]}

        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[{"pid": 1}]), \
                 mock.patch.object(USAGE, "_antigravity_endpoints", return_value=[("http", 1, "", False)]), \
                 mock.patch.object(USAGE, "_antigravity_request", side_effect=request):
                self.assertIsNone(USAGE.fetch_antigravity_quota()["account"])
                first = USAGE.fetch_antigravity_quota()
                self.assertEqual(first["account"].casefold(), "one@example.test")
                path = Path(USAGE.PROVIDER_QUOTA_CACHE)
                state = json.loads(path.read_text())
                for entry in state["providers"]["antigravity"]["quota"]["entries"]:
                    entry["quota"]["updated"] -= 4000
                path.write_text(json.dumps(state))
                switched = USAGE.fetch_antigravity_quota()
                self.assertEqual(len(switched["accounts"]), 1)
                self.assertEqual(switched["account"], "two@example.test")
                self.assertTrue(switched.get("mixed_since"))
                self.assertTrue(USAGE._quota_has_multiple_antigravity_accounts({"antigravity": switched}))

    def test_mixed_cycle_resumes_after_the_last_weekly_reset(self):
        now = int(USAGE._time.time())
        active = [{"pid": 1}, {"pid": 2}]
        def collect(process, *args):
            marker = str(process["pid"])
            quota = {"available": True, "account": marker,
                     "account_id": USAGE._provider_credential_marker("antigravity-account", marker),
                     "updated": now, "windows": [
                         {"id": "antigravity-gemini-5h", "reset": now + 5},
                         {"id": "antigravity-gemini-weekly", "reset": now + 5000},
                         {"id": "antigravity-3p-weekly", "reset": now + 7000}]}
            return {"marker": marker, "quota": quota, "endpoint": 0}, None
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=active), \
                 mock.patch.object(USAGE, "_antigravity_instance_quota", side_effect=collect), \
                 mock.patch.object(USAGE._time, "time", return_value=now) as clock:
                self.assertEqual(USAGE.fetch_antigravity_quota()["mixed_since"], now)
                active.pop()
                clock.return_value = now + 6000
                self.assertEqual(USAGE.fetch_antigravity_quota()["mixed_since"], now)
                clock.return_value = now + 7001
                self.assertNotIn("mixed_since", USAGE.fetch_antigravity_quota())

    def test_multi_account_refresh_isolated_across_windows_failures_and_switches(self):
        processes = [{"pid": 1}, {"pid": 2}, {"pid": 3}]
        identities = {1: "a@example.test", 2: "b@example.test", 3: "A@example.test"}
        fractions = {1: 0.1, 2: 0.9, 3: 0.1}
        failed = set()

        def request(endpoint, path, body, *, timeout=2):
            pid = endpoint[1]
            if pid in failed:
                raise TimeoutError()
            if path.endswith("GetUserStatus"):
                return {"userStatus": {"email": identities[pid]}}
            return {"groups": [{"displayName": "Gemini Models", "buckets": [
                {"bucketId": "gemini-5h", "remainingFraction": fractions[pid]}]}]}

        def collect():
            result = USAGE.fetch_antigravity_quota()
            accounts = {account["account"].lower(): account for account in result["accounts"]}
            self.assertEqual(len(accounts), len(result["accounts"]))
            self.assertNotIn("antigravity", USAGE._sync_safe_usage_payload({"antigravity": result}))
            return result, accounts

        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=processes), \
                 mock.patch.object(USAGE, "_antigravity_endpoints", side_effect=lambda p: [
                     ("http", p["pid"], "", False)]), \
                 mock.patch.object(USAGE, "_antigravity_request", side_effect=request):
                first, accounts = collect()
                self.assertEqual(set(accounts), {"a@example.test", "b@example.test"})
                self.assertEqual(accounts["a@example.test"]["windows"][1]["used_pct"], 90)
                self.assertEqual(accounts["b@example.test"]["windows"][1]["used_pct"], 10)
                self.assertEqual(first["account_id"], accounts["a@example.test"]["account_id"])
                self.assertEqual(USAGE._quota_antigravity_readings({"antigravity": first}, 0), {})

                failed.update((1, 3))
                result, accounts = collect()
                self.assertEqual(result["account"], "b@example.test")
                self.assertTrue(accounts["a@example.test"]["stale"])
                self.assertFalse(accounts["b@example.test"]["stale"])

                processes[:] = [{"pid": 2}]
                identities[2] = "c@example.test"
                fractions[2] = 0.4
                result, accounts = collect()
                self.assertEqual(result["account"], "c@example.test")
                self.assertEqual(result["windows"][1]["used_pct"], 60)
                self.assertTrue(accounts["b@example.test"]["stale"])
                self.assertEqual(accounts["b@example.test"]["windows"][1]["used_pct"], 10)
                processes.clear()
                _, accounts = collect()
                self.assertTrue(all(value["stale"] for value in accounts.values()))

    def test_antigravity_user_status_only_supplies_account_identity(self):
        identity = USAGE._antigravity_user_identity({"userStatus": {
            "email": "test@example.com", "userTier": {"name": "Google AI Pro"},
            "cascadeModelConfigData": {"clientModelConfigs": [
                {"label": "Gemini Pro", "quotaInfo": {"remainingFraction": 1}},
            ]},
        }})
        self.assertEqual(identity, {"plan": "Google AI Pro", "account": "test@example.com"})

    def test_antigravity_scan_skips_ps_after_an_empty_result(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.object(
                    USAGE.subprocess, "run",
                    return_value=mock.Mock(stdout=b"" if USAGE._IS_WINDOWS else "")) as run:
                self.assertEqual(USAGE._antigravity_running_processes(now_epoch=1000), [])
                self.assertEqual(run.call_count, 1)

                self.assertEqual(USAGE._antigravity_running_processes(now_epoch=1080), [])
                self.assertEqual(run.call_count, 1)

                USAGE._antigravity_running_processes(
                    now_epoch=1000 + USAGE._ANTIGRAVITY_SCAN_MISS_TTL)
                self.assertEqual(run.call_count, 2)

                USAGE._antigravity_running_processes(now_epoch=500)
                self.assertEqual(run.call_count, 3)

    def test_antigravity_scan_cache_never_hides_a_running_process(self):
        executable = (r"C:\Apps\Antigravity\language_server_windows_x64.exe" if USAGE._IS_WINDOWS
                      else "/Applications/Antigravity.app/Contents/Resources/language_server_macos_arm")
        output = (f"321 {executable} "
                  "--csrf_token language-token --app_data_dir antigravity")
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            Path(USAGE.ANTIGRAVITY_SCAN_CACHE).write_text(
                json.dumps({"empty_at": 900}), encoding="utf-8")
            # This test counts process scans, independently of credential discovery.
            with mock.patch.object(USAGE, "_discover_antigravity_credentials", return_value={}), \
                    mock.patch.object(
                        USAGE.subprocess, "run", return_value=mock.Mock(
                            stdout=output.encode("utf-8") if USAGE._IS_WINDOWS else output)) as run:
                processes = USAGE._antigravity_running_processes(now_epoch=2000)
                self.assertEqual([item["pid"] for item in processes], [321])
                self.assertFalse(Path(USAGE.ANTIGRAVITY_SCAN_CACHE).exists())

                USAGE._antigravity_running_processes(now_epoch=2001)
                self.assertEqual(run.call_count, 2)
                if not USAGE._IS_WINDOWS:
                    self.assertEqual(run.call_args.args[0], ["/bin/ps", "-ax", "-o", "pid=,command="])

    def test_antigravity_request_is_loopback_only_and_sends_csrf(self):
        with mock.patch.object(USAGE, "_provider_json_request", return_value={}) as request:
            USAGE._antigravity_request(
                ("https", 64123, "csrf-token", True),
                "/exa.language_server_pb.LanguageServerService/GetUserStatus",
                {"metadata": {}},
            )

        args, kwargs = request.call_args
        self.assertEqual(
            args[0],
            "https://127.0.0.1:64123/exa.language_server_pb.LanguageServerService/GetUserStatus",
        )
        self.assertEqual(kwargs["headers"]["X-Codeium-Csrf-Token"], "csrf-token")
        self.assertEqual(kwargs["headers"]["Connect-Protocol-Version"], "1")
        self.assertTrue(kwargs["allow_insecure_loopback_tls"])

    def test_provider_cache_is_scoped_to_credentials_without_storing_secret(self):
        with tempfile.TemporaryDirectory() as tmp:
            USAGE._USER_DIR = tmp
            USAGE.PROVIDER_QUOTA_CACHE = str(Path(tmp, "provider_quota_cache.json"))
            marker = USAGE._provider_credential_marker("sub2api", "secret-a", "https://api.test")
            quota = {"available": True, "windows": [], "updated": 1_800_000_000}
            USAGE._save_provider_quota_cache("sub2api", marker, quota, fetched_at=1_800_000_000)

            cache_text = Path(USAGE.PROVIDER_QUOTA_CACHE).read_text(encoding="utf-8")
            self.assertNotIn("secret-a", cache_text)
            if not USAGE._IS_WINDOWS:
                self.assertEqual(Path(USAGE.PROVIDER_QUOTA_CACHE).stat().st_mode & 0o777, 0o600)
            self.assertEqual(
                USAGE._cached_provider_quota(
                    "sub2api", marker, max_age=60, now_epoch=1_800_000_030
                )["available"],
                True,
            )
            other = USAGE._provider_credential_marker("sub2api", "secret-b", "https://api.test")
            self.assertIsNone(USAGE._cached_provider_quota(
                "sub2api", other, max_age=60, now_epoch=1_800_000_030
            ))

    def test_provider_accounts_are_not_written_to_sync_snapshots(self):
        payload = {
            "claude": {"ranges": {}},
            "cursor": {"account": "cursor@example.com"},
            "zed": {"account": "octocat"},
            "sub2api": {"available": True},
            "zai": {"available": True},
            "antigravity": {"account": "gemini@example.com"},
            "_errors": {"antigravity_quota": "local-only diagnostic", "claude": "unreadable log",
                        "opencode_go_quota": "local-only diagnostic"},
            "opencode": {"ranges": {"today": {"out": 10}}, "quota": {"available": True}},
            "grok_bot": {
                "ranges": {"today": {"sessions": 1}},
                "quota": {
                    "available": True,
                    "usage": {"ranges": {"today": {"tokens": 99}}},
                },
            },
        }
        snapshot = USAGE._sync_safe_usage_payload(payload)

        self.assertIn("claude", snapshot)
        for provider in ("cursor", "zed", "sub2api", "zai", "antigravity"):
            self.assertNotIn(provider, snapshot)
        self.assertEqual(snapshot["grok_bot"], payload["grok_bot"])
        self.assertEqual(snapshot["opencode"], {"ranges": {"today": {"out": 10}}})
        self.assertIn("quota", payload["opencode"])
        self.assertEqual(snapshot["_errors"], {"claude": "unreadable log"})
        self.assertIn("antigravity_quota", payload["_errors"])
        self.assertIn("cursor", payload)

    def test_antigravity_proc_env_edge_cases(self):
        self.assertEqual(USAGE._antigravity_proc_env(0), {})
        self.assertEqual(USAGE._antigravity_proc_env(-1), {})
        self.assertEqual(USAGE._antigravity_proc_env(None), {})

    def test_antigravity_discover_credentials_from_environ(self):
        with mock.patch.dict(os.environ, {
            "ANTIGRAVITY_CSRF_TOKEN": "env-token",
            "ANTIGRAVITY_LS_ADDRESS": "localhost:63041",
        }):
            with mock.patch.object(USAGE, "_antigravity_proc_env", return_value={}):
                creds = USAGE._discover_antigravity_credentials([{"pid": 12345}])
            self.assertEqual(creds[12345], ("env-token", 63041))

    def test_antigravity_discover_credentials_from_cache_and_proc_env(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {}, clear=True):
            self.isolate_cache(Path(tmp))
            cred_cache = Path(tmp) / "antigravity_credentials.json"
            cred_cache.write_text(json.dumps({
                "credentials": {"123": {"token": "cached-token", "port": 50001}}
            }))
            with mock.patch.object(USAGE, "ANTIGRAVITY_CREDENTIALS_CACHE", str(cred_cache)):
                creds = USAGE._discover_antigravity_credentials([{"pid": 123}])
                self.assertEqual(creds[123], ("cached-token", 50001))

            with mock.patch.object(USAGE, "ANTIGRAVITY_CREDENTIALS_CACHE", str(Path(tmp) / "missing.json")), \
                    mock.patch.object(USAGE, "_antigravity_proc_env", return_value={
                        "ANTIGRAVITY_CSRF_TOKEN": "proc-token",
                        "ANTIGRAVITY_LS_ADDRESS": "127.0.0.1:50002",
                    }):
                creds = USAGE._discover_antigravity_credentials([{"pid": 456}])
                self.assertEqual(creds[456], ("proc-token", 50002))

    def test_antigravity_missing_credentials_only_checks_identified_process(self):
        processes = [{"pid": 123, "csrf_token": "daemon-token"}, {"pid": 456}]
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform), mock.patch.dict(os.environ, {}, clear=True), \
                    mock.patch.object(USAGE.sys, "platform", platform), \
                    mock.patch.object(USAGE, "_IS_WINDOWS", False), \
                    mock.patch.object(USAGE, "_load_json", return_value={}), \
                    mock.patch.object(USAGE, "_antigravity_proc_env", return_value={}) as proc_env, \
                    mock.patch("subprocess.run") as run, mock.patch("glob.glob") as glob:
                self.assertEqual(USAGE._discover_antigravity_credentials(processes), {})
                proc_env.assert_called_once_with(456)
                run.assert_not_called()
                glob.assert_not_called()

    def test_antigravity_endpoints_dual_protocol_and_csrf(self):
        process = {"pid": 999, "csrf_token": "token-xyz", "ls_port": 63041}
        with mock.patch.object(USAGE, "_antigravity_listening_ports", return_value=[63040, 63041]):
            endpoints = USAGE._antigravity_endpoints(process)
            self.assertNotIn(("http", 63040, "token-xyz", True), endpoints)
            self.assertNotIn(("https", 63040, "token-xyz", True), endpoints)
            self.assertIn(("http", 63041, "token-xyz", True), endpoints)
            self.assertIn(("https", 63041, "token-xyz", True), endpoints)

        no_csrf = {"pid": 999, "csrf_token": ""}
        with mock.patch.object(USAGE, "_antigravity_listening_ports", return_value=[63040]):
            endpoints = USAGE._antigravity_endpoints(no_csrf)
            self.assertIn(("http", 63040, "", False), endpoints)
            self.assertIn(("https", 63040, "", False), endpoints)

    def test_antigravity_rejects_stale_token_whose_ls_port_is_dead(self):
        process = {"pid": 321, "kind": "cli", "csrf_token": "",
                   "extension_port": None, "extension_csrf_token": None}
        with mock.patch.object(USAGE, "_antigravity_listening_ports", return_value=[51213]):
            saved = USAGE._antigravity_attach_credentials([process], {321: ("stale-token", 54570)})
        self.assertEqual(process["csrf_token"], "")
        self.assertEqual(saved, {})

        with mock.patch.object(USAGE, "_antigravity_listening_ports", return_value=[51213]):
            saved = USAGE._antigravity_attach_credentials([process], {321: ("fresh-token", 51213)})
        self.assertEqual(process["csrf_token"], "fresh-token")
        self.assertEqual(process["ls_port"], 51213)
        self.assertEqual(saved["321"], {"token": "fresh-token", "port": 51213})

    def test_antigravity_hub_daemon_file_limits_ports_and_keeps_token_in_memory(self):
        output = ("4321 /Applications/Antigravity.app/Contents/Resources/bin/language_server\n"
                  "4322 /usr/bin/unrelated-local-service\n")
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            daemon = Path(tmp, "daemon")
            daemon.mkdir()
            Path(daemon, "hub_63042.json").write_text(json.dumps({
                "pid": 4321, "httpsPort": 63041, "httpPort": 63042,
                "csrfToken": "daemon-token",
            }), encoding="utf-8")
            Path(daemon, "hub_63043.json").write_text(json.dumps({
                "pid": 4322, "httpsPort": 63043, "csrfToken": "unrelated-fixture",
            }), encoding="utf-8")
            with mock.patch.object(USAGE, "ANTIGRAVITY_DAEMON_DIRS", (str(daemon),)), \
                    mock.patch.object(USAGE, "_IS_WINDOWS", False), \
                    mock.patch.object(USAGE.subprocess, "run", return_value=mock.Mock(stdout=output)), \
                    mock.patch.object(USAGE, "_antigravity_pid_alive", return_value=True), \
                    mock.patch.object(USAGE, "_antigravity_listening_ports",
                                      return_value=[63041, 63042, 63043]), \
                    mock.patch.object(USAGE, "_discover_antigravity_credentials") as legacy:
                processes = USAGE._antigravity_running_processes()
                self.assertEqual([proc["pid"] for proc in processes], [4321])
                endpoints = USAGE._antigravity_endpoints(processes[0])
            legacy.assert_not_called()
            saved = json.loads(Path(USAGE.ANTIGRAVITY_CREDENTIALS_CACHE).read_text())
            self.assertEqual(saved["credentials"], {})

        self.assertEqual(endpoints, [
            ("https", 63041, "daemon-token", True),
            ("http", 63042, "daemon-token", True),
        ])

    def test_antigravity_cli_daemon_file_matches_cli_process_and_keeps_token_in_memory(self):
        self.assertIn(
            os.path.join(USAGE.HOME, ".gemini", "antigravity-cli", "daemon"),
            USAGE.ANTIGRAVITY_DAEMON_DIRS,
        )
        output = ("5321 /Users/tester/.local/bin/agy\n"
                  "5322 /usr/bin/unrelated-local-service\n"
                  "5323 /Applications/Antigravity.app/Contents/Resources/bin/language_server\n")
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            daemon = Path(tmp, "daemon")
            daemon.mkdir()
            Path(daemon, "cli_61149.json").write_text(json.dumps({
                "pid": 5321, "httpsPort": 0, "httpPort": 61149,
                "lsVersion": "1.6.0", "csrfToken": "cli-daemon-token",
                "subclientType": "cli",
            }), encoding="utf-8")
            Path(daemon, "cli_61150.json").write_text(json.dumps({
                "pid": 5322, "httpsPort": 0, "httpPort": 61150,
                "csrfToken": "unrelated-cli-fixture", "subclientType": "cli",
            }), encoding="utf-8")
            Path(daemon, "cli_61151.json").write_text(json.dumps({
                "pid": 5323, "httpsPort": 0, "httpPort": 61151,
                "csrfToken": "ide-mismatch-fixture", "subclientType": "cli",
            }), encoding="utf-8")
            with mock.patch.object(USAGE, "ANTIGRAVITY_DAEMON_DIRS", (str(daemon),)), \
                    mock.patch.object(USAGE, "_IS_WINDOWS", False), \
                    mock.patch.object(USAGE.subprocess, "run", return_value=mock.Mock(stdout=output)), \
                    mock.patch.object(USAGE, "_antigravity_pid_alive", return_value=True), \
                    mock.patch.object(USAGE, "_antigravity_listening_ports",
                                      return_value=[61149, 61150, 61151]), \
                    mock.patch.object(USAGE, "_discover_antigravity_credentials") as legacy:
                processes = USAGE._antigravity_running_processes()
                self.assertEqual([proc["pid"] for proc in processes], [5321])
                endpoints = USAGE._antigravity_endpoints(processes[0])
            legacy.assert_not_called()
            saved = json.loads(Path(USAGE.ANTIGRAVITY_CREDENTIALS_CACHE).read_text())
            self.assertEqual(saved["credentials"], {})

        self.assertEqual(endpoints, [("http", 61149, "cli-daemon-token", True)])

    def test_antigravity_cli_daemon_file_ignores_dead_pid_or_unlisted_port(self):
        output = "5321 /Users/tester/.local/bin/agy\n"
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            daemon = Path(tmp, "daemon")
            daemon.mkdir()
            Path(daemon, "cli_61149.json").write_text(json.dumps({
                "pid": 5321, "httpsPort": 0, "httpPort": 61149,
                "csrfToken": "cli-daemon-token", "subclientType": "cli",
            }), encoding="utf-8")
            with mock.patch.object(USAGE, "ANTIGRAVITY_DAEMON_DIRS", (str(daemon),)), \
                    mock.patch.object(USAGE, "_IS_WINDOWS", False), \
                    mock.patch.object(USAGE.subprocess, "run", return_value=mock.Mock(stdout=output)), \
                    mock.patch.object(USAGE, "_antigravity_pid_alive", return_value=True), \
                    mock.patch.object(USAGE, "_antigravity_listening_ports", return_value=[69999]), \
                    mock.patch.object(USAGE, "_discover_antigravity_credentials", return_value={}):
                processes = USAGE._antigravity_running_processes()
                self.assertEqual(len(processes), 1)
                self.assertEqual(processes[0]["csrf_token"], "")
                self.assertNotIn("daemon_cli_endpoints", processes[0])

    def test_antigravity_daemon_file_with_dead_pid_is_ignored(self):
        with tempfile.TemporaryDirectory() as tmp:
            daemon = Path(tmp, "daemon")
            daemon.mkdir()
            Path(daemon, "ls_fixture.json").write_text(json.dumps({
                "pid": 4321, "httpsPort": 63041, "csrfToken": "daemon-token",
            }), encoding="utf-8")
            with mock.patch.object(USAGE, "ANTIGRAVITY_DAEMON_DIRS", (str(daemon),)), \
                    mock.patch.object(USAGE, "_antigravity_pid_alive", return_value=False):
                entries = USAGE._antigravity_daemon_credentials()
                processes = USAGE._antigravity_merge_daemon_processes([], entries)

        self.assertEqual(entries, [])
        self.assertEqual(processes, [])

    def test_antigravity_endpoints_ignore_dead_ls_port(self):
        process = {"pid": 9, "csrf_token": "token", "ls_port": 54570,
                   "ports": [51213], "daemon_ports": []}
        endpoints = USAGE._antigravity_endpoints(process)
        self.assertEqual(endpoints, [], "Do not send a stale credential to a different listener")

        unknown = {"pid": 9, "csrf_token": "token", "ls_port": 54570, "ports": []}
        endpoints = USAGE._antigravity_endpoints(unknown)
        self.assertEqual(endpoints, [], "Missing ownership information must fail closed")

    def test_antigravity_fetch_keeps_other_processes_after_csrf_rejection(self):
        process = {"pid": 777, "csrf_token": "bad-token", "ports": [63040]}
        endpoints = [("http", 63040, "bad-token", True),
                     ("https", 63040, "bad-token", True)]
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            Path(USAGE.ANTIGRAVITY_CREDENTIALS_CACHE).write_text(json.dumps({
                "credentials": {
                    "777": {"token": "bad-token", "port": 63040},
                    "888": {"token": "other-token", "port": 63041},
                }
            }), encoding="utf-8")
            with mock.patch.object(USAGE, "_antigravity_running_processes",
                                   return_value=[process]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints",
                                      return_value=endpoints), \
                    mock.patch.object(USAGE, "_antigravity_request",
                                      side_effect=[OSError("SSL record layer failure"),
                                                   RuntimeError("HTTP 401")]):
                with self.assertRaises(RuntimeError) as raised:
                    USAGE.fetch_antigravity_quota()
            saved = json.loads(
                Path(USAGE.ANTIGRAVITY_CREDENTIALS_CACHE).read_text(encoding="utf-8"))

        self.assertIn("HTTP 401", str(raised.exception))
        self.assertNotIn("777", saved["credentials"])
        self.assertIn("888", saved["credentials"])

    def test_antigravity_fetch_fallback_on_http_or_ssl_error(self):
        process = {"pid": 888, "csrf_token": "valid-token"}
        endpoints = [
            ("http", 63040, "valid-token", True),
            ("https", 63040, "valid-token", True),
        ]
        summary = {"groups": [{"displayName": "Gemini Models", "buckets": [
            {"bucketId": "gemini-5h", "remainingFraction": 0.8},
        ]}]}
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[process]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=endpoints):
                # 第一次请求 (http) 报 400，第二次请求 (https) 成功
                with mock.patch.object(USAGE, "_antigravity_request",
                                       side_effect=[RuntimeError("HTTP 400"), {}, summary]) as request:
                    quota = USAGE.fetch_antigravity_quota()
                    self.assertTrue(quota["available"])
                    self.assertEqual(quota["windows"][1]["used_pct"], 20.0)
                    self.assertEqual(request.call_count, 3)

    def test_antigravity_csrf_bypasses_environment_and_system_proxies(self):
        import urllib.request
        token = "fixture-only-csrf"

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                self.rfile.read(int(self.headers.get("Content-Length", "0")))
                self.server.records.append(dict(self.headers))
                body = json.dumps({"source": self.server.label}).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *_args):
                pass

        servers = []
        for label in ("proxy", "target"):
            server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            server.label, server.records = label, []
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            self.addCleanup(thread.join)
            self.addCleanup(server.server_close)
            self.addCleanup(server.shutdown)
            servers.append(server)
        proxy, target = servers
        proxy_url = f"http://127.0.0.1:{proxy.server_port}"
        process = {"pid": 0, "csrf_token": token, "ls_port": target.server_port}
        with mock.patch.object(USAGE, "_antigravity_listening_ports", return_value=[target.server_port]):
            endpoint = next(e for e in USAGE._antigravity_endpoints(process) if e[0] == "http")
        for source in ("environment", "system"):
            with self.subTest(source=source):
                proxy.records.clear()
                target.records.clear()
                environment = {"http_proxy": proxy_url} if source == "environment" else {}
                discovery = (mock.patch("urllib.request.getproxies", return_value={"http": proxy_url})
                             if source == "system" else mock.patch(
                                 "urllib.request.getproxies", wraps=urllib.request.getproxies))
                # No environment or system loopback exclusion may protect this request.
                with mock.patch.dict(os.environ, environment, clear=True), discovery, \
                        mock.patch("urllib.request.proxy_bypass", return_value=False):
                    self.assertNotIn("NO_PROXY", os.environ)
                    self.assertNotIn("no_proxy", os.environ)
                    response = USAGE._antigravity_request(endpoint, "/fixture", {})
                self.assertEqual(proxy.records, [], "proxy must receive no request or headers")
                self.assertEqual(response, {"source": "target"})
                self.assertEqual(len(target.records), 1)
                self.assertEqual(target.records[0]["X-Codeium-Csrf-Token"], token)

    def test_provider_external_https_keeps_proxy_support_and_tls_verification(self):
        import ssl
        import urllib.request
        response = mock.MagicMock()
        response.__enter__.return_value.read.return_value = b"{}"
        proxy_url = "http://127.0.0.1:1"
        built = []
        original_build = urllib.request.build_opener
        def capture_opener(*handlers):
            opener = original_build(*handlers)
            built.append(opener)
            return opener
        with mock.patch("urllib.request.getproxies", return_value={"https": proxy_url}), \
                mock.patch("urllib.request.build_opener", side_effect=capture_opener) as build, \
                mock.patch("urllib.request.OpenerDirector.open", return_value=response), \
                mock.patch.object(ssl, "_create_unverified_context") as insecure:
            USAGE._provider_json_request(
                "https://quota.fixture.invalid/usage", allow_insecure_loopback_tls=True)
        insecure.assert_not_called()
        self.assertFalse(any(isinstance(h, urllib.request.ProxyHandler) for h in build.call_args.args))
        proxies = [h for h in built[0].handlers if isinstance(h, urllib.request.ProxyHandler)]
        self.assertEqual(proxies[0].proxies, {"https": proxy_url})
        tls = [h for h in built[0].handlers if isinstance(h, urllib.request.HTTPSHandler)]
        self.assertEqual(len(tls), 1)
        context = tls[0]._context or ssl.create_default_context()
        self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)
        self.assertTrue(context.check_hostname)

    def test_provider_proxy_bypass_is_limited_to_loopback_hosts(self):
        import urllib.request
        response = mock.MagicMock()
        response.__enter__.return_value.read.return_value = b"{}"
        for host, local in (("127.0.0.1", True), ("127.0.0.2", True),
                            ("[::1]", True), ("localhost", True),
                            ("localhost.fixture.invalid", False), ("192.0.2.1", False)):
            with self.subTest(host=host), \
                    mock.patch("urllib.request.build_opener", wraps=urllib.request.build_opener) as build, \
                    mock.patch("urllib.request.OpenerDirector.open", return_value=response):
                USAGE._provider_json_request(f"http://{host}/fixture")
            proxies = [h for h in build.call_args.args if isinstance(h, urllib.request.ProxyHandler)]
            self.assertEqual(len(proxies), int(local))
            if local:
                self.assertEqual(proxies[0].proxies, {})

    def test_exhausted_provider_cache_rechecks_hourly_and_validates_future_skew(self):
        now = 1800000000
        quota = {"available": True, "windows": [
            {"used_pct": 100, "reset": now + 7 * 86400},
        ]}
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            for fetched_at, expected in ((now - 3599, True), (now - 3600, False),
                                         (now - 86400, False), (now + 301, False),
                                         (now + 300, True)):
                USAGE._save_provider_quota_cache("antigravity", "fixture", quota, fetched_at=fetched_at)
                for reader in (lambda **kw: USAGE._cached_provider_quota("antigravity", "fixture", **kw),
                               lambda **kw: USAGE._latest_cached_provider_quota("antigravity", **kw)):
                    with self.subTest(fetched_at=fetched_at, reader=reader):
                        self.assertEqual(reader(max_age=60, now_epoch=now) is not None, expected)

    def test_exhausted_provider_cache_cannot_hide_another_reset_window(self):
        now = 1800000000
        for used in (20, 100):
            for reverse in (False, True):
                windows = [{"used_pct": used, "reset": now - 1},
                           {"used_pct": 100, "reset": now + 86400}]
                if reverse:
                    windows.reverse()
                quota = {"available": True, "windows": windows}
                with self.subTest(used=used, reverse=reverse), tempfile.TemporaryDirectory() as tmp:
                    self.isolate_cache(Path(tmp))
                    USAGE._save_provider_quota_cache("antigravity", "fixture", quota, fetched_at=now - 500)
                    self.assertIsNone(USAGE._cached_provider_quota(
                        "antigravity", "fixture", max_age=60, now_epoch=now))
                    self.assertIsNone(USAGE._latest_cached_provider_quota(
                        "antigravity", max_age=60, now_epoch=now))

    def test_provider_cache_historical_fallback_keeps_history_and_skew_check(self):
        now = 1800000000
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            for exhausted in (False, True):
                quota = {"available": True, "windows": [
                    {"used_pct": 100 if exhausted else 20, "reset": now + 86400},
                    {"used_pct": 20, "reset": now - 1},
                ]}
                USAGE._save_provider_quota_cache("antigravity", "fixture", quota, fetched_at=now - 86400)
                for reader in (lambda **kw: USAGE._cached_provider_quota("antigravity", "fixture", **kw),
                               lambda **kw: USAGE._latest_cached_provider_quota("antigravity", **kw)):
                    history = reader(max_age=None, now_epoch=now, stale=True)
                    self.assertEqual(history["windows"], quota["windows"])
                    self.assertTrue(history["stale"])
                    self.assertEqual(history["source"], "cache")
                    history["windows"].clear()
                    self.assertEqual(len(reader(max_age=None, now_epoch=now)["windows"]), 2)
                    USAGE._save_provider_quota_cache("antigravity", "fixture", quota, fetched_at=now + 301)
                    self.assertIsNone(reader(max_age=None, now_epoch=now))
                    USAGE._save_provider_quota_cache("antigravity", "fixture", quota, fetched_at=now - 86400)

    def test_antigravity_quota_exhausted_sleep_retention(self):
        quota = {
            "available": True,
            "windows": [
                {"id": "antigravity-gemini-weekly", "used_pct": 50.0, "reset": 1800003600},
                {"id": "antigravity-gemini-5h", "used_pct": 100.0, "reset": 1800001800},
            ],
            "updated": 1800000000,
        }
        reset_at = USAGE._provider_quota_exhausted_reset_at(quota, now_epoch=1800000100)
        self.assertEqual(reset_at, 1800001800.0)

        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            marker = "exhausted-marker"
            USAGE._save_provider_quota_cache("antigravity", marker, quota, fetched_at=1800000000)

            # 在 reset 之前，即使超过常规 TTL（如 300 秒），也依然复用缓存
            cached = USAGE._cached_provider_quota("antigravity", marker, max_age=60, now_epoch=1800000500)
            self.assertIsNotNone(cached)
            self.assertTrue(cached["available"])

            # 超过 reset 之后，正常过期返回 None
            expired = USAGE._cached_provider_quota("antigravity", marker, max_age=60, now_epoch=1800002000)
            self.assertIsNone(expired)

    def test_antigravity_cli_never_reads_children_or_other_processes(self):
        processes = [{"pid": 9001, "kind": "cli"}]
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {}, clear=True):
            self.isolate_cache(Path(tmp))
            with mock.patch.object(USAGE, "_antigravity_proc_env", return_value={}) as proc_env, \
                    mock.patch.object(USAGE.subprocess, "run", side_effect=AssertionError):
                self.assertEqual(USAGE._discover_antigravity_credentials(processes), {})
            proc_env.assert_called_once_with(9001)

    def test_antigravity_rejects_unowned_shared_and_missing_ports(self):
        for ports, claimed in (([], 61300), ([61301], 61300), ([61300], None), ([61300], 61300)):
            procs = [{"pid": 1, "ports": ports}, {"pid": 2, "ports": [61300]}]
            self.assertEqual(USAGE._antigravity_attach_credentials(procs, {1: ("fixture", claimed)}), {})
            self.assertNotIn("csrf_token", procs[0])
        for address in ("remote.invalid:61300", "127.0.0.1:65536", "localhost:0", "", "file:///x"):
            self.assertIsNone(USAGE._antigravity_local_credential({
                "ANTIGRAVITY_CSRF_TOKEN": "fixture", "ANTIGRAVITY_LS_ADDRESS": address,
            }))

    def test_antigravity_known_listener_only_and_no_new_credential_persistence(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            proc = {"pid": 313, "kind": "cli", "ports": [5001, 5002], "csrf_token": ""}
            with mock.patch.object(USAGE, "_antigravity_process_infos", return_value=[proc]), \
                    mock.patch.object(USAGE, "_antigravity_daemon_credentials", return_value=[]), \
                    mock.patch.object(USAGE, "_antigravity_proc_env", return_value={
                        "ANTIGRAVITY_CSRF_TOKEN": "private-fixture", "ANTIGRAVITY_LS_ADDRESS": "localhost:5001",
                    }), mock.patch.object(USAGE.subprocess, "run", return_value=mock.Mock(stdout="")), \
                    mock.patch.object(USAGE, "_windows_powershell", return_value=""):
                active = USAGE._antigravity_running_processes()
            self.assertEqual({p for _, p, _, _ in USAGE._antigravity_endpoints(active[0])}, {5001})
            for path in Path(tmp).glob("*.json"):
                self.assertNotIn("private-fixture", path.read_text())
            self.assertFalse(hasattr(USAGE, "record_antigravity_credentials"))

    def test_antigravity_attach_credentials_does_not_cross_assign_port_owner(self):
        proc_a = {"pid": 3609, "kind": "cli", "csrf_token": "", "ports": [54937, 54938]}
        proc_b = {"pid": 9881, "kind": "cli", "csrf_token": "", "ports": [57439, 57440]}
        discovered = {
            3609: ("token-b", 57440),
            9881: ("token-b", 57440),
        }
        saved = USAGE._antigravity_attach_credentials([proc_a, proc_b], discovered)
        self.assertEqual(proc_a["csrf_token"], "")
        self.assertEqual(proc_b["csrf_token"], "token-b")
        self.assertEqual(proc_b["ls_port"], 57440)
        self.assertEqual(saved, {"9881": {"token": "token-b", "port": 57440}})

    def test_antigravity_running_cli_auth_failure_falls_back_to_latest_cached_snapshot(self):
        now = int(USAGE.datetime.now().timestamp())
        new_proc = {"pid": 9999, "kind": "cli", "csrf_token": "", "ports": [57440]}
        endpoints = [("http", 57440, "", False)]
        cached_quota = {
            "available": True,
            "plan": "Google AI Pro",
            "account": "cached@example.com",
            "windows": [
                {"id": "antigravity-gemini-weekly", "title": "Gemini 周", "used_pct": 12.0,
                 "reset": now + 500000, "window_minutes": 10080, "detail": None, "usage_known": True},
                {"id": "antigravity-gemini-5h", "title": "Gemini 5h", "used_pct": 25.0,
                 "reset": now + 10000, "window_minutes": 300, "detail": None, "usage_known": True},
            ],
            "details": [],
            "source": "antigravity-local",
            "updated": now - 600,
            "stale": False,
        }
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            USAGE._save_provider_quota_cache("antigravity", "old-pid-marker", cached_quota, fetched_at=now - 600)
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[new_proc]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=endpoints), \
                    mock.patch.object(USAGE, "_antigravity_request", side_effect=RuntimeError("HTTP 401")):
                fallback = USAGE.fetch_antigravity_quota()
        self.assertTrue(fallback["available"])
        self.assertTrue(fallback["stale"])
        self.assertEqual(fallback["source"], "cache")
        self.assertEqual(fallback["account"], "cached@example.com")
        self.assertEqual([w["used_pct"] for w in fallback["windows"]], [12.0, 25.0])

    def test_antigravity_stale_inherited_environ_does_not_shadow_live_credentials(self):
        procs = [{"pid": 3609, "kind": "cli", "ports": [54938]},
                 {"pid": 9881, "kind": "cli", "ports": [57440]}]
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {
            "ANTIGRAVITY_CSRF_TOKEN": "stale", "ANTIGRAVITY_LS_ADDRESS": "localhost:56275",
        }):
            self.isolate_cache(Path(tmp))
            Path(USAGE.ANTIGRAVITY_CREDENTIALS_CACHE).write_text(json.dumps({
                "credentials": {"3609": {"token": "cached-live", "port": 54938}}
            }), encoding="utf-8")
            with mock.patch.object(USAGE, "_antigravity_proc_env", side_effect=lambda pid: {} if pid == 3609 else {
                "ANTIGRAVITY_CSRF_TOKEN": "own-live", "ANTIGRAVITY_LS_ADDRESS": "localhost:57440",
            }):
                discovered = USAGE._discover_antigravity_credentials(procs)
                USAGE._antigravity_attach_credentials(procs, discovered)
        self.assertEqual([p.get("csrf_token") for p in procs], ["cached-live", "own-live"])

    def test_antigravity_fetch_tries_remaining_live_process_before_returning_stale_fallback(self):
        now = int(USAGE.datetime.now().timestamp())
        proc_no_csrf = {"pid": 1001, "kind": "cli", "csrf_token": "", "ports": [50001]}
        proc_live = {"pid": 1002, "kind": "cli", "csrf_token": "live-token", "ports": [50002]}
        ep_no_csrf = [("http", 50001, "", False)]
        ep_live = [("http", 50002, "live-token", True)]
        stale_cached = {
            "available": True,
            "plan": "Google AI Pro",
            "account": "old@example.com",
            "windows": [
                {"id": "antigravity-gemini-5h", "title": "Gemini 5h", "used_pct": 8.0,
                 "reset": now + 3600, "window_minutes": 300, "detail": None, "usage_known": True},
            ],
            "details": [],
            "source": "antigravity-local",
            "updated": now - 600,
            "stale": False,
        }
        live_summary = {
            "groups": [{
                "displayName": "Gemini",
                "buckets": [{
                    "bucketId": "5h",
                    "remainingFraction": 0.92,
                    "resetTime": "2026-12-16T17:25:00Z",
                }],
            }]
        }
        live_status = {"userStatus": {"email": "new@example.com", "userTier": {"name": "Google AI Pro"}}}

        def fake_endpoints(proc):
            return ep_no_csrf if proc["pid"] == 1001 else ep_live

        called_ports = []

        def fake_request(ep, path, body, **_kwargs):
            called_ports.append(ep[1])
            if ep[1] == 50001:
                raise RuntimeError("HTTP 401")
            if path.endswith("RetrieveUserQuotaSummary"):
                return live_summary
            return live_status

        with tempfile.TemporaryDirectory() as tmp:
            self.isolate_cache(Path(tmp))
            marker_1001 = USAGE._provider_credential_marker(
                "antigravity", "quota-summary-v4", 1001, "", ep_no_csrf)
            USAGE._save_provider_quota_cache("antigravity", marker_1001, stale_cached, fetched_at=now - 600)
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[proc_no_csrf, proc_live]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", side_effect=fake_endpoints), \
                    mock.patch.object(USAGE, "_antigravity_request", side_effect=fake_request):
                quota = USAGE.fetch_antigravity_quota(force=True)
        self.assertTrue(quota["available"])
        self.assertFalse(quota["stale"])
        self.assertEqual(quota["account"], "new@example.com")
        # 有 csrf_token 的进程应优先被请求，无需先撞无凭据进程的 401
        self.assertEqual(called_ports[0], 50002)


if __name__ == "__main__":
    unittest.main()
