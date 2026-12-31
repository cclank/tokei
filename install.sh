#!/usr/bin/env bash
# Run only from an inspected Tokei checkout or the desktop app's verified setup bundle.
# Usage: bash install.sh --repo git@github.com:OWNER/PRIVATE.git [--name DEVICE] [--interval 30]
set -eu
umask 077
SOURCE="$(cd -- "$(dirname -- "$0")" && pwd -P)"
REPO=""
NAME=""
INTERVAL=30
FIRST_SYNC=1
while [[ $# -gt 0 ]]; do
    case $1 in
        --repo) REPO="$2"; shift 2 ;;
        --name) NAME="$2"; shift 2 ;;
        --interval) INTERVAL="$2"; shift 2 ;;
        --no-initial-sync) FIRST_SYNC=0; shift ;;
        *) echo "未知安装选项" >&2; exit 1 ;;
    esac
done
[[ "$INTERVAL" =~ ^([1-9]|[1-5][0-9])$ ]] || { echo "同步间隔必须是 1 到 59 分钟" >&2; exit 1; }
[ -n "$NAME" ] || NAME=$(hostname -s)
TOKEI_DIR="$HOME/.tokei"
SYNC_DIR="$TOKEI_DIR/sync"

# 1. Validate before Git, filesystem changes or printing any user-provided value.
python3 -I -B - "$REPO" "$NAME" "$SOURCE" "$TOKEI_DIR" <<'PY'
import os, re, sys
from pathlib import Path
remote, name, source, dest = sys.argv[1:]
host = r"[a-zA-Z0-9][a-zA-Z0-9.-]*"
if not re.fullmatch(r"(?:git@" + host + r":|(?:https://|ssh://(?:git@)?)" + host +
                    r"(?::[0-9]{1,5})?/)[a-zA-Z0-9._/-]+", remote):
    sys.exit("请使用不含凭据的 HTTPS 或 SSH 私有仓库地址")
if (not name or name != name.strip() or name in (".", "..") or len(name) > 128
        or any(ord(c) < 32 or c in '/\\' for c in name)):
    sys.exit("设备名称无效")
root = Path(dest)
src = Path(source)
if root.is_symlink() or (root / "sync").is_symlink() or (root / "sync" / ".git").is_symlink():
    sys.exit("同步目录不能是符号链接")
if (root / "sync").resolve() in (src, *src.parents):
    sys.exit("请从 Tokei 发行源码运行安装器，不要从数据仓库执行")
for rel in ("usage.30s.py", "scripts/tokei-sync.sh"):
    path = src / rel
    if not path.is_file() or path.is_symlink() or path.resolve() != path:
        sys.exit("缺少可信的 Tokei 采集器或同步脚本")
PY

# 2. A data remote is never an install source. Do not pull or push until both destinations match.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_EXEC_PATH GIT_CONFIG GIT_CONFIG_COUNT \
    GIT_CONFIG_PARAMETERS GIT_CONFIG_SYSTEM GIT_CONFIG_GLOBAL GIT_SSH GIT_SSH_COMMAND
export GIT_ALLOW_PROTOCOL=ssh:https GIT_NO_REPLACE_OBJECTS=1
setup_git() {
    /usr/bin/git -c core.hooksPath=/dev/null -c core.fsmonitor=false -c http.followRedirects=false \
        -c fetch.recurseSubmodules=false -c protocol.ext.allow=never "$@"
}
mkdir -p "$TOKEI_DIR"
if [ ! -d "$SYNC_DIR/.git" ]; then
    setup_git clone --no-recurse-submodules -- "$REPO" "$SYNC_DIR"
fi
if [ "$(setup_git -C "$SYNC_DIR" remote get-url --all origin)" != "$REPO" ] ||
   [ "$(setup_git -C "$SYNC_DIR" remote get-url --push --all origin)" != "$REPO" ]; then
    echo "同步仓库与指定的收发地址不一致，已停止" >&2
    exit 1
fi

# 3. Preflight the two local programs; no installation hooks or remote code.
bash -n "$SOURCE/scripts/tokei-sync.sh"

# 4. 检测已有解码器。安装器不会修改系统 Python。
if python3 -I -B - >/dev/null 2>&1 <<'PY'
try:
    from compression import zstd
except ImportError:
    import zstandard
PY
then
    echo "[✓] zstd 解码已可用"
else
    echo "[!] 缺少 zstd 解码器，压缩事件暂时跳过。可使用 Python 3.14+ 或隔离环境。"
    echo "    python3 -m venv \"$TOKEI_DIR/venv\""
    echo "    \"$TOKEI_DIR/venv/bin/python\" -m pip install zstandard"
fi

# 5. Preserve unrelated settings. Replace regular files atomically, never follow a destination link.
python3 -I -B - "$SOURCE" "$TOKEI_DIR" "$REPO" "$NAME" "$INTERVAL" <<'PY'
import hashlib, json, os, sys, tempfile
from pathlib import Path
src, target = map(Path, sys.argv[1:3])
remote, device, interval = sys.argv[3:]
script = (src / "usage.30s.py").read_bytes()
runner = (src / "scripts/tokei-sync.sh").read_bytes()
if not script or len(script) > 8 * 1024 * 1024 or not runner:
    sys.exit("采集器文件无效")
compile(script, "usage.30s.py", "exec")
def safe(p):
    if p.is_symlink() or (p.exists() and not p.is_file()):
        sys.exit("发现异常的安装目标，已停止")
def install(p, data, mode):
    safe(p)
    fd, temp = tempfile.mkstemp(dir=target)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            os.fchmod(f.fileno(), mode)
        os.replace(temp, p)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)
cfg = target / "config.json"
for name in ("config.json", "usage.30s.py", "tokei-sync.sh"):
    safe(target / name)
config = json.loads(cfg.read_bytes()) if cfg.exists() else {}
if not isinstance(config, dict):
    sys.exit("无法保留现有配置，请先检查 config.json")
config.update(sync_dir=str(target / "sync"), device_id=device, auto_sync=True,
              sync_interval=int(interval), sync_remote=remote,
              sync_collector_sha256=hashlib.sha256(script).hexdigest())
for name in ("pricing.json", "pricing_overrides.json"):
    p = src / name
    if p.is_file() and not p.is_symlink() and not (target / name).exists():
        install(target / name, p.read_bytes(), 0o600)
install(target / "usage.30s.py", script, 0o700)
install(target / "tokei-sync.sh", runner, 0o700)
install(cfg, json.dumps(config, ensure_ascii=False, indent=2).encode(), 0o600)
PY

# 6. Keep the existing cadence and replace only Tokei's own prior crontab line.
if ! previous=$(LC_ALL=C crontab -l 2>&1); then
    case "$previous" in
        *"no crontab for "*) previous="" ;;
        *) echo "无法读取现有 crontab，未修改定时任务" >&2; exit 1 ;;
    esac
fi
{
    printf '%s\n' "$previous" | grep -vE '^\*/[0-9]+ +\* +\* +\* +\* +"?[^ ]*/\.tokei/(tokei-sync|sync)\.sh"?( |$)' || true
    printf '*/%s * * * * "$HOME/.tokei/tokei-sync.sh" >/dev/null 2>&1\n' "$INTERVAL"
} | crontab -
echo "Tokei 已安装，每 $INTERVAL 分钟同步一次。"
if [ "$FIRST_SYNC" -eq 1 ]; then
    /bin/sh "$TOKEI_DIR/tokei-sync.sh"
fi
