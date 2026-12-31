"""Codex #189. No user credentials, network requests or OS trust changes."""
import io
import json
import os
import ssl
import subprocess
import tempfile
import unittest
import urllib.error
import urllib.request
import urllib.response
from email.message import Message
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE


def certificate_error(code):
    error = ssl.SSLCertVerificationError("synthetic verification failure")
    error.verify_code = code
    return urllib.error.URLError(error)


class CodexSystemTLSTests(unittest.TestCase):
    auth = {"access_token": "fixture-bearer", "account_id": "fixture-account"}

    def test_never_contacts_redirect_destination_for_quota_or_reset_cards(self):
        requests = []

        def redirect(handler, request):
            requests.append(request.full_url)
            headers = Message()
            headers["Location"] = "https://example.invalid/redirected"
            response = urllib.response.addinfourl(io.BytesIO(), headers, request.full_url, 302)
            response.msg = "Found"
            return response

        endpoints = [USAGE._CODEX_USAGE_URL, USAGE._CODEX_RESET_CARDS_URL]
        with mock.patch.object(urllib.request.HTTPSHandler, "https_open", redirect), \
                mock.patch.object(urllib.request, "getproxies", return_value={}), \
                mock.patch.object(USAGE.subprocess, "run") as run:
            for url in endpoints:
                with self.assertRaises(urllib.error.HTTPError) as caught:
                    USAGE._codex_verified_get(url, self.auth, 128)
                self.assertEqual(caught.exception.code, 302)
                self.assertTrue(caught.exception.closed)
        self.assertEqual(requests, endpoints)
        run.assert_not_called()

    def test_only_missing_ca_key_usage_retries_and_the_result_is_cached(self):
        payload = {"rate_limit": {"secondary_window": {
            "used_percent": 6, "limit_window_seconds": 604800, "reset_at": 2147483647,
        }}, "plan_type": "pro"}
        reply = subprocess.CompletedProcess([], 0, stdout=json.dumps(payload).encode() + b"\n200")
        with tempfile.TemporaryDirectory() as root:
            path, cache = Path(root, "auth.json"), Path(root, "cache.json")
            path.write_text(json.dumps({"tokens": self.auth}))
            with mock.patch.dict(os.environ, {"ZED_TOKEN": "not-for-curl", "CURL_CA_BUNDLE": "not-trusted",
                                              "TOKEI_CODEX_LIVE_QUOTA": "1"}, clear=True), \
                    mock.patch.object(USAGE, "CODEX_AUTH", str(path)), \
                    mock.patch.object(USAGE, "CODEX_QUOTA_CACHE", str(cache)), \
                    mock.patch.object(USAGE, "_codex_is_custom_provider", return_value=False), \
                    mock.patch.object(USAGE, "sys", platform="darwin"), \
                    mock.patch("urllib.request.getproxies", return_value={"https": "https://proxy.invalid"}), \
                    mock.patch("urllib.request.proxy_bypass", return_value=False), \
                    mock.patch("urllib.request.OpenerDirector.open", side_effect=certificate_error(92)) as opener, \
                    mock.patch.object(USAGE.subprocess, "run", return_value=reply) as run:
                limits, plan, _ = USAGE.fetch_codex_live_limits()
                self.assertEqual((100 - limits["secondary"]["used_percent"], plan), (94, "pro"))
                self.assertEqual(USAGE.fetch_codex_live_limits()[0], limits)
                self.assertNotIn("fixture-", cache.read_text())
            opener.assert_called_once()
            run.assert_called_once()
            argv, kwargs = run.call_args.args[0], run.call_args.kwargs
            self.assertEqual(argv[:2], ["/usr/bin/curl", "-q"])
            self.assertEqual(argv[-1], "https://chatgpt.com/backend-api/wham/usage")
            self.assertNotIn("fixture-", repr(argv))
            self.assertEqual(kwargs["env"], {"https_proxy": "https://proxy.invalid"})
            self.assertIn(b"Authorization: Bearer fixture-bearer\n", kwargs["input"])
            self.assertIn(b"ChatGPT-Account-Id: fixture-account\n", kwargs["input"])
            self.assertIn("--no-location", argv)
            self.assertEqual(argv[argv.index("--proto") + 1], "=https")
            self.assertTrue({"-k", "--insecure", "-L", "--location"}.isdisjoint(argv))

    def test_no_fallback_on_bad_host_expiry_untrusted_roots_http_or_other_platforms(self):
        errors = [certificate_error(code) for code in (10, 18, 20, 62)]
        errors += [urllib.error.URLError("offline"), urllib.error.HTTPError(
            USAGE._CODEX_USAGE_URL, 401, "", {}, io.BytesIO())]
        self.addCleanup(errors[-1].close)
        for platform, error in [("darwin", e) for e in errors] + [
                ("linux", certificate_error(92)), ("win32", certificate_error(92))]:
            with self.subTest(platform=platform, error=error), \
                    mock.patch.object(USAGE, "sys", platform=platform), \
                    mock.patch("urllib.request.OpenerDirector.open", side_effect=error), \
                    mock.patch.object(USAGE.subprocess, "run") as run:
                with self.assertRaises(urllib.error.URLError):
                    USAGE._codex_verified_get(USAGE._CODEX_USAGE_URL, self.auth, 256)
                run.assert_not_called()

    def test_bodyless_error_keeps_its_status_on_both_transports(self):
        for status in (401, 429):
            for fallback in (False, True):
                original = (certificate_error(92) if fallback else
                            urllib.error.HTTPError(USAGE._CODEX_RESET_CARDS_URL, status, "", {}, None))
                reply = subprocess.CompletedProcess([], 0, stdout=f"\n{status}".encode())
                with self.subTest(status=status, fallback=fallback), \
                        mock.patch.object(USAGE, "sys", platform="darwin"), \
                        mock.patch("urllib.request.getproxies", return_value={}), \
                        mock.patch("urllib.request.OpenerDirector.open", side_effect=original), \
                        mock.patch.object(USAGE.subprocess, "run", return_value=reply) as run:
                    with self.assertRaises(urllib.error.HTTPError) as caught:
                        USAGE._codex_verified_get(USAGE._CODEX_RESET_CARDS_URL, self.auth, 256)
                    self.assertEqual(caught.exception.code, status)
                    self.assertEqual(run.call_count, int(fallback))
                    if fallback:
                        self.assertTrue(caught.exception.closed)

    def test_invalid_headers_unexpected_destination_or_response_are_rejected(self):
        with mock.patch("urllib.request.OpenerDirector.open") as opener, mock.patch.object(USAGE.subprocess, "run") as run:
            for args in (("https://other.invalid", self.auth),
                         (USAGE._CODEX_USAGE_URL, {"access_token": "bad\r\ninjected"}),
                         (USAGE._CODEX_USAGE_URL, dict(self.auth, account_id="wrong\nheader"))):
                with self.assertRaises(ValueError):
                    USAGE._codex_verified_get(*args, 256)
            opener.assert_not_called()
            run.assert_not_called()
        for code, body in [(60, b"{}\n200"), (0, b"{}\n307"), (0, b"malformed"),
                           (0, b" " * 257 + b"\n200"), (0, b"{}\n403")]:
            with self.subTest(code=code, body_length=len(body)), \
                    mock.patch.object(USAGE, "sys", platform="darwin"), \
                    mock.patch("urllib.request.getproxies", return_value={}), \
                    mock.patch("urllib.request.OpenerDirector.open", side_effect=certificate_error(92)), \
                    mock.patch.object(USAGE.subprocess, "run", return_value=subprocess.CompletedProcess(
                        [], code, stdout=body)):
                with self.assertRaises((ValueError, urllib.error.HTTPError)):
                    USAGE._codex_verified_get(USAGE._CODEX_RESET_CARDS_URL, self.auth, 256)
