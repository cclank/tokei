import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

from test_codex_limits import USAGE


class SharedMagpieTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.log = Path(directory.name) / "usage.jsonl"
        patch = mock.patch.object(USAGE, "_MAGPIE_USAGE_FILE", str(self.log))
        patch.start()
        self.addCleanup(patch.stop)
        self.row = dict(req="group/auto", response_id="read-once-id", session="s",
                        served="glm-5.2", agent="claude", status=200, body="fixture-private")
        self.digest = USAGE._magpie_response_digest(self.row["response_id"])

    def write(self, *rows):
        self.log.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")
        return USAGE._magpie_file_signature()

    def lookup(self, sig, agent):
        answers, _ = USAGE._magpie_served_models(sig, None, {self.digest}, agent)
        return answers.get((self.row["req"], self.digest), {}).get("s")

    def test_one_read_for_shared_window_no_raw_payload_or_response_id(self):
        sig = self.write(self.row, dict(self.row, agent="pi", served="kimi-k3", provider="moonshotai"),
                         dict(self.row, agent="codex", served="gpt-6-astra"))
        with mock.patch.object(USAGE, "_magpie_read_records", wraps=USAGE._magpie_read_records) as read:
            with USAGE._magpie_scan_window():
                self.assertEqual(self.lookup(sig, "claude"), "z-ai/glm-5.2")
                self.assertEqual(self.lookup(sig, "pi"), "moonshotai/kimi-k3")
                self.assertEqual(self.lookup(sig, "codex"), "openai/gpt-6-astra")
                self.assertEqual(read.call_count, 1)
                data = repr(USAGE._MAGPIE_WINDOW.get())
                self.assertNotIn(self.row["response_id"], data)
                self.assertNotIn(self.row["body"], data)
            self.assertIsNone(USAGE._MAGPIE_WINDOW.get())
            with USAGE._magpie_scan_window():
                self.lookup(sig, "pi")
                self.assertEqual(read.call_count, 2)

    def test_invalid_cross_client_and_unsuccessful_routes_ignored(self):
        for agent in ("claude", "pi", "codex"):
            with self.subTest(agent=agent):
                base = dict(self.row, agent=agent)
                sig = self.write(*(dict(base, **change) for change in (
                    {"req": []}, {"req": {}}, {"status": 404}, {"status": 200.1},
                    {"err": "failed"}, {"handed_on": True}, {"agent": "zcode"},
                    {"rejected": True}, {"err_type": "blocked"}, {"source": "mcp"},
                    {"source": "probe"}, {"source": "search"},
                    {"agent": []}, {"session": ["s"]}, {"response_id": {}},
                    {"served": "private/model"}, {"served": "bad model\nx"})))
                self.assertIsNone(self.lookup(sig, agent))

    def test_rewrite_and_previous_window_are_not_reused(self):
        sig = self.write(self.row)
        with USAGE._magpie_scan_window():
            self.assertEqual(self.lookup(sig, "claude"), "z-ai/glm-5.2")
            sig = self.write(dict(self.row, served="grok-4.7", status="200"))
            answers, _ = USAGE._magpie_served_models(sig, sig[:2], {self.digest}, "claude")
            self.assertEqual(answers[("group/auto", self.digest)]["s"], "x-ai/grok-4.7")
            self.assertIsNone(self.lookup(sig, "codex"))

    def test_non_routed_claude_context_suffix_preserved(self):
        normal = {"type": "assistant", "message": {"model": "claude-opus-4-6[1m]",
                  "usage": {"input_tokens": 1, "output_tokens": 1}}}
        self.assertEqual(USAGE._claude_usage(normal)["model"], normal["message"]["model"])
