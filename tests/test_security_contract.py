"""Offline guardrails. No provider, credential store or external scan service is contacted."""
import io
import json
import os
from pathlib import Path
import re
import unittest
from unittest import mock
from urllib.parse import urlsplit
import urllib.request

from test_codex_limits import USAGE as U

ROOT = Path(__file__).resolve().parents[1]


class CollectorSecurityTests(unittest.TestCase):
    def test_new_literal_hosts_require_review(self):
        # Tripwire for changes, not a network policy. Documentation, issuer and UI links
        # are included. Constructed URLs and user-supplied endpoints still need manual review.
        reviewed = set("""
            aistudio.google.com antigravity.google api-docs.deepseek.com api.anthropic.com
            api.github.com api.kimi.com api.orcarouter.ai api.minimax.io api.openai.com api.z.ai api2.cursor.sh
            auth.x.ai chatgpt.com cli-chat-proxy.grok.com cloud.zed.dev console.opencode.ai
            cursor.com developers.openai.com dl.lanshuagent.com doubao.com github.com
            help.openai.com open.bigmodel.cn openai.com opencode.ai openrouter.ai
            raw.githubusercontent.com staging.zed.dev tokei-ops.lanshuagent.com vite.dev
            www.bigmodel.cn www.doubao.com www.minimax.cn www.minimax.io www.minimaxi.com
            zed.dev localhost 127.0.0.1 ::1 tokei.invalid api.example.com doubao.com.evil.test
        """.split())
        files = [ROOT / name for name in ("usage.30s.py", "doubaowork-quota.js",
                 "windows/native_bridge.py", "windows/vite.config.ts", "install.sh", "scripts/tokei-sync.sh")]
        for directory in ("Tokei/Sources", "windows/src", "windows/src-tauri/src"):
            files.extend(path for path in (ROOT / directory).rglob("*")
                         if path.suffix in (".swift", ".rs", ".py", ".ts", ".tsx", ".js", ".mjs"))
        self.assertGreater(len(files), 30)
        for file in files:
            for address in re.findall(r"""(?i)\b(?:https?|wss?)://(?=[\w\[])[^\s/\\'"{}\x60<>]+""",
                                      file.read_text(encoding="utf-8")):
                host = urlsplit(address).hostname
                if host:
                    self.assertIn(host.lower(), reviewed, str(file.relative_to(ROOT)))
        self.assertEqual(U._QODER_IDE_HOSTS, {"global": "api.qoder.com", "cn": "api.qoder.com.cn"})

    def test_packages_use_registry_digests_and_no_install_hooks(self):
        windows = ROOT / "windows"
        package = json.loads((windows / "package.json").read_text(encoding="utf-8"))
        for lifecycle in ("preinstall", "install", "postinstall", "prepare"):
            self.assertNotIn(lifecycle, package["scripts"])
        for section in ("dependencies", "devDependencies"):
            for spec in package[section].values():
                self.assertRegex(spec, r"^[~^]?[0-9][0-9.]*$")
        lock = (windows / "pnpm-lock.yaml").read_text(encoding="utf-8")
        records = re.findall(r"(?m)^    resolution: (.+)$", lock)
        self.assertTrue(records)
        for record in records:
            self.assertRegex(record, r"^\{integrity: sha512-[A-Za-z0-9+/]{86}==\}$")
        cargo = (windows / "src-tauri/Cargo.lock").read_text(encoding="utf-8")
        for record in cargo.split("[[package]]")[1:]:
            if record.startswith('\nname = "tokei"\n'):
                continue
            self.assertIn('\nsource = "registry+https://github.com/rust-lang/crates.io-index"\n', record)
            self.assertRegex(record, r'\nchecksum = "[0-9a-f]{64}"\n')

    def test_only_allowed_keys_can_travel_over_native_pipe(self):
        keys = dict.fromkeys(U._MAC_PROVIDER_KEY_NAMES, "fixture-only")
        keys.update(TOKEI_OPENCODE_GO_API_KEY="legacy", PATH="untrusted", OTHER="unrelated")
        encoded = json.dumps(keys).encode()
        for platform, host, allowed in (
                ("win32", "tauri", U._PROVIDER_KEY_NAMES), ("linux", "tauri", U._PROVIDER_KEY_NAMES),
                ("darwin", "macos", U._MAC_PROVIDER_KEY_NAMES), ("darwin", "tauri", ()),
                ("linux", "macos", ()), ("win32", "", ())):
            with self.subTest(platform=platform, host=host), \
                    mock.patch.object(U, "_IS_WINDOWS", platform == "win32"), \
                    mock.patch.object(U, "_IS_LINUX", platform == "linux"), \
                    mock.patch.object(U.sys, "platform", platform), \
                    mock.patch.object(U.sys, "stdin", mock.Mock(buffer=io.BytesIO(encoded))), \
                    mock.patch.dict(os.environ, {"TOKEI_HOST": host, "TOKEI_PROVIDER_KEYS_STDIN": "1"}, clear=True):
                self.assertEqual(U._read_provider_keys_from_stdin(), dict.fromkeys(allowed, "fixture-only"))
                self.assertEqual(U._read_provider_keys_from_stdin(), {})
                if allowed:
                    self.assertNotIn("TOKEI_PROVIDER_KEYS_STDIN", os.environ)

    def test_oversized_or_invalid_pipe_is_ignored(self):
        for raw in [b"{}", b"not-json", b"null", b'{"SUB2API_API_KEY":1}', b" " * 65536 + b"{}"]:
            with mock.patch.dict(os.environ, {"TOKEI_HOST": "tauri", "TOKEI_PROVIDER_KEYS_STDIN": "1"}, clear=True), \
                    mock.patch.object(U, "_IS_WINDOWS", True), \
                    mock.patch.object(U.sys, "stdin", mock.Mock(buffer=io.BytesIO(raw))):
                self.assertEqual(U._read_provider_keys_from_stdin(), {})

    def test_helpers_never_inherit_account_keys(self):
        secrets = dict.fromkeys((*U._MAC_PROVIDER_KEY_NAMES, "OPENCODE_API_KEY", "KIMI_API_KEY",
                                 "TOKEI_CLAUDE_QUOTA_JSON", "ANTIGRAVITY_CSRF_TOKEN", "PYTHONPATH",
                                 "GITHUB_TOKEN", "SSH_AUTH_SOCK", "OTHER_UNRELATED_TOKEN"), "fixture-only")
        with mock.patch.dict(os.environ, secrets):
            for env in (U._child_env(), U._network_child_env()):
                self.assertFalse(secrets.keys() & env.keys())
                self.assertNotIn("fixture-only", env.values())

    def test_credential_opener_never_follows_redirects(self):
        opener = U._no_redirect_opener()
        handlers = [h for h in opener.handlers if isinstance(h, urllib.request.HTTPRedirectHandler)]
        self.assertEqual(len(handlers), 1)
        req = urllib.request.Request("https://api.kimi.com/", headers={"Authorization": "Bearer fixture"})
        for status in (301, 302, 303, 307, 308):
            self.assertIsNone(handlers[0].redirect_request(req, None, status, "", {}, "https://other.invalid/"))

    def test_annual_dashboard_and_diagnostics_do_not_prepare_keys(self):
        source = (ROOT / "Tokei/Sources/Tokei/DataLoader.swift").read_text()
        raw = source.split("static func runScriptRaw", 1)[1].split("proc.environment =", 1)[0]
        self.assertIn('args.last == "--separate-cursor"', raw)
        self.assertIn("if !localOnly && liveJSON", raw)
        self.assertIn("proc.standardInput = pipe", raw)
        for path in ("Tokei/Sources/Tokei/PanelView.swift", "windows/src/pages/settings/diagnostics.ts"):
            self.assertIn('["--json", "--no-sync-snapshot", "--local-only"]', (ROOT / path).read_text())

    def test_ci_downloads_are_pinned_and_checkout_does_not_keep_tokens(self):
        workflows = ROOT / ".github/workflows"
        for file in workflows.glob("*.yml"):
            text = file.read_text()
            for ref in re.findall(r"(?m)^\s*(?:-\s+)?uses:\s+([^\s#]+)", text):
                if not ref.startswith("./"):
                    self.assertRegex(ref, r"^[\w./-]+@[0-9a-f]{40}$", file.name)
            self.assertEqual(text.count("uses: actions/checkout@"), text.count("persist-credentials: false"))
            self.assertNotIn("pull_request_target:", text)
        win = (workflows / "windows.yml").read_text()
        self.assertRegex(win, r'EMBED_PYTHON_SHA256: "[0-9a-f]{64}"')
        self.assertLess(win.index("Get-FileHash python-embed.zip"), win.index("Expand-Archive python-embed.zip"))
        self.assertIn("--require-hashes -r windows/requirements-embed.txt", win)
        for command in re.findall(r"python -m pip install [^\n]+", win):
            self.assertIn("--require-hashes", command)
            self.assertIn("--only-binary=:all:", command)
        ci = (ROOT / "tests/requirements-ci.txt").read_text().replace("\\\n", " ")
        for row in ci.splitlines():
            if row.strip() and not row.startswith("#"):
                self.assertRegex(row, r"^[\w.-]+==[\w.]+(?:\s+--hash=sha256:[0-9a-f]{64})+$")
        for row in (ROOT / "windows/requirements-embed.txt").read_text().splitlines():
            if row.strip() and not row.startswith("#"):
                self.assertRegex(row, r"^[\w.-]+==[\w.]+ --hash=sha256:[0-9a-f]{64}$")
