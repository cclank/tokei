"""Exercise the user-facing installer and single-file sync in an offline temporary HOME."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "Tokei/Sources/TokeiUpdateSecurity"
REMOTE = "https://example.invalid/private/usage.git"
COLLECTOR = """import json, os
from pathlib import Path
def write_sync_snapshot(*, local_only):
    assert local_only and 'UNRELATED_ACCOUNT_TOKEN' not in os.environ
    cfg = _load_tokei_config()
    path = Path(cfg['sync_dir']) / (cfg['device_id'] + '.json')
    path.write_text(json.dumps({'synthetic_count': 13}))
    return 0
"""


@unittest.skipUnless(os.name == "posix" and Path("/usr/bin/git").exists() and shutil.which("bash"),
                     "The headless installer uses POSIX Git and Bash")
class LinuxSetupTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.home = self.root / "home"
        self.data = self.home / ".tokei"
        self.repo = self.data / "sync"
        self.src = self.root / "src"
        for directory in (self.repo, self.src / "scripts", self.root / "bin"):
            directory.mkdir(parents=True)
        self.env = dict(HOME=str(self.home), PATH=f"{self.root}/bin:{os.environ['PATH']}",
                        UNRELATED_ACCOUNT_TOKEN="fixture", GIT_ALLOW_PROTOCOL="file",
                        GIT_CONFIG_NOSYSTEM="1", TMPDIR=str(self.root), LC_ALL="C")
        self.cron = self.home / "test-crontab"
        self.cron.write_text("# preserve this entry\n")
        self.executable("crontab", """#!/bin/sh
if [ "$1" = "-l" ]; then cat "$HOME/test-crontab"; else cat > "$HOME/test-crontab"; fi
""")
        # The collector must never import Python from the sync checkout, even at startup.
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "Offline")
        self.git("config", "user.email", "test@example.invalid")
        for filename in ("json.py", "usage.30s.py"):
            (self.repo / filename).write_text("raise RuntimeError('data repo used as code')\n")
        (self.repo / "peer.json").write_text("{}")
        self.git("add", "--", "json.py", "usage.30s.py", "peer.json")
        self.git("commit", "-qm", "seed")
        self.upstream = self.root / "upstream.git"
        self.git("clone", "-q", "--bare", ".", str(self.upstream))
        self.git("remote", "add", "origin", str(self.upstream))
        self.git("fetch", "-q", "origin", "main")
        # Only the synthetic address is displayed. Real Git is restricted to file transport.
        self.executable("fixture-git", """#!/bin/sh
case " $* " in
  *" remote get-url --push --all origin "*) cat "$HOME/push"; exit 0 ;;
  *" remote get-url --all origin "*) cat "$HOME/fetch"; exit 0 ;;
  *" fetch origin "*|*" push origin "*) echo operation >> "$HOME/transport" ;;
  *" clone "*) exit 15 ;;
esac
export GIT_ALLOW_PROTOCOL=file
exec /usr/bin/git "$@"
""")
        (self.home / "push").write_text(REMOTE)
        (self.home / "fetch").write_text(REMOTE)
        for name in ("install.sh", "scripts/tokei-sync.sh"):
            text = (ROOT / name).read_text()
            # Stub the absolute Git path and both crontab calls, even if PATH handling changes.
            text = text.replace("/usr/bin/git", str(self.root / "bin/fixture-git"))
            text = text.replace("crontab -l", f"{self.root}/bin/crontab -l")
            text = text.replace("| crontab -", f"| {self.root}/bin/crontab -")
            (self.src / name).write_text(text)
        (self.src / "usage.30s.py").write_text(COLLECTOR)

    def executable(self, name, text):
        p = self.root / "bin" / name
        p.write_text(text)
        p.chmod(0o700)

    def command(self, *args, ok=True, input_text=None):
        run = subprocess.run(args, cwd=self.repo, env=self.env, timeout=35, text=True,
                             input=input_text, capture_output=True)
        if ok:
            self.assertEqual(run.returncode, 0, run.stderr)
        else:
            self.assertNotEqual(run.returncode, 0)
        return run

    def git(self, *args):
        return self.command("/usr/bin/git", *args).stdout.strip()

    def install(self, remote=REMOTE, ok=True):
        return self.command("bash", self.src / "install.sh", "--no-initial-sync", "--repo", remote,
                            "--name", "fixture", ok=ok)

    def sync(self, ok=True):
        return self.command("/bin/sh", self.data / "tokei-sync.sh", ok=ok)

    def test_reject_untrusted_sources_and_credentials(self):
        for bad in ("https://token@host.invalid/private.git", "https://host.invalid/a?x=abc",
                    "git@remote:x\necho", "file:///tmp/u", "--upload-pack=bad", ""):
            with self.subTest(bad=bad):
                reply = self.install(bad, ok=False)
                if bad:
                    self.assertNotIn(bad, reply.stdout + reply.stderr)
        (self.src / "usage.30s.py").unlink()
        self.install(ok=False)
        self.assertFalse((self.data / "usage.30s.py").exists())
        self.assertFalse((self.data / "config.json").exists())
        self.assertFalse((self.home / "transport").exists())

    def test_local_git_only_uploads_device_snapshot_and_keeps_settings(self):
        cfg = self.data / "config.json"
        cfg.write_text('{"keep": true}')
        self.install()
        self.install()
        self.assertTrue(json.loads(cfg.read_bytes())["keep"])
        self.assertTrue(self.cron.read_text().startswith("# preserve this entry\n"))
        self.assertEqual(self.cron.read_text().count("tokei-sync.sh"), 1)
        self.assertNotEqual((self.data / "usage.30s.py").read_bytes(), (self.repo / "usage.30s.py").read_bytes())
        self.sync()
        self.assertEqual(self.git("--git-dir", str(self.upstream), "diff", "--name-only", "HEAD^", "HEAD"),
                         "fixture.json")
        self.assertEqual(self.git("rev-parse", "HEAD"), self.git("--git-dir", str(self.upstream), "rev-parse", "HEAD"))
        self.assertEqual(json.loads((self.repo / "fixture.json").read_text()), {"synthetic_count": 13})

    def test_destination_change_unrelated_files_and_collector_tampering_stop_sync(self):
        (self.home / "push").write_text("https://other.invalid/repo.git")
        self.install(ok=False)
        (self.home / "push").write_text(REMOTE)
        self.install()
        initial = self.git("rev-parse", "HEAD")
        for key in ("push", "fetch"):
            (self.home / key).write_text(REMOTE + "\nhttps://other.invalid/additional.git")
            self.sync(ok=False)
            self.assertFalse((self.home / "transport").exists())
            (self.home / key).write_text(REMOTE)
        foreign = self.repo / "private.txt"
        foreign.write_text("fixture")
        self.sync(ok=False)
        self.assertTrue(foreign.is_file())
        foreign.unlink()
        (self.data / "usage.30s.py").write_text("open('ran','w').close()")
        self.sync(ok=False)
        self.assertFalse((self.repo / "ran").exists())
        self.assertEqual(self.git("--git-dir", str(self.upstream), "rev-parse", "HEAD"), initial)

    @unittest.skipUnless(sys.platform == "darwin", "Native macOS copy command")
    def test_native_copy_command_checks_hash_and_disallows_redirects_before_install(self):
        program = self.src / "probe.swift"
        program.write_text(r'''import Foundation
@main enum Probe {
    static func main() {
        for s in ["git@host.invalid:user/private", "ssh://git@host.invalid:22/u/p.git",
                  "https://host.invalid/u/p.git"] { precondition(LinuxSyncSetup.shareableRemote(s)) }
        for s in ["https://u:p@host.invalid/u/p", "git@host:x\n", "https://host.invalid/a?q=z",
                  "https://host.invalid/a#b", "ssh://token@host/b", "--help", "file:///tmp/path"] {
            precondition(!LinuxSyncSetup.shareableRemote(s))
        }
        let r = URL(fileURLWithPath: CommandLine.arguments[1])
        print(LinuxSyncSetup(resources: r)!.command(remote: CommandLine.arguments[2])!)
    }
}
''')
        binary = self.root / "probe"
        self.command("swiftc", "-parse-as-library", APP / "UpdateSecurity.swift", APP / "LinuxSyncSetup.swift",
                     program, "-o", binary)
        # Stand-ins stop before any external Git, download or scheduler can run.
        (self.src / "linux-install.sh").write_text('echo installed > "$HOME/flag"\n')
        (self.src / "tokei-sync.sh").write_text("exit 1\n")
        script = self.command(binary, self.src, REMOTE).stdout
        self.assertIn(hashlib.sha256(COLLECTOR.encode()).hexdigest(), script)
        self.assertIn("curl -q --proto '=https'", script)
        self.assertNotIn("--location", script)
        self.command("bash", "-n", input_text=script)
        self.executable("curl", """#!/bin/sh
while [ "$1" != "--output" ]; do shift; done
cp "$HOME/data" "$2"
cat "$HOME/status"
""")
        for content, status, ok in ((COLLECTOR, "302", False), ("untrusted", "200", False), (COLLECTOR, "200", True)):
            (self.home / "status").write_text(status)
            (self.home / "data").write_text(content)
            self.command("bash", ok=ok, input_text=script)
            self.assertEqual((self.home / "flag").exists(), ok)
