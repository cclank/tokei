# Tokei Collector Skill

采集本机 AI 工具用量数据,同步到共享 Git 仓库,供 Tokei 面板聚合展示。

## 安装

告诉远程 Agent:

```
安装 tokei-collector skill,同步仓库: <your-repo-url>,设备名: <server-name>
```

使用 Mac 应用中已校验的「远程 Linux」命令，或从核验过的 Tokei 发布源码根目录安装。请先核对私有仓库、权限和同步范围，详见[配置指南](skills/tokei-setup.md)。

```bash
bash install.sh --repo git@github.com:OWNER/PRIVATE-REPO.git --name my-server
```

## 工作原理

1. 克隆同步 Git 仓库到 `~/.tokei/sync/`
2. 每 30 分钟校验采集器摘要和收发地址，按本机缓存生成已脱敏的用量快照
3. 写入 `~/.tokei/sync/<device-name>.json`
4. 仅提交本机 JSON，再通过 `git fetch + rebase + push` 重试同步，避免多设备并发分叉
5. 本地 Tokei 从同一仓库读取,自动聚合所有设备数据

## 支持的工具

自动采集以下工具的本地日志(有就采,没有跳过):

- Claude Code (`~/.claude/`)
- Codex (`~/.codex/`)
- Gemini CLI (`~/.gemini/`)
- Grok Build (`~/.grok/`)
- Qoder Desktop (`~/Library/Application Support/Qoder/`)
- QoderWork (`~/Library/Application Support/QoderWork/`)
- Qoder CLI (`~/.qoder/projects/`)
- Qoder CN (`~/.qoder-cn/projects/`)
- Hermes (`~/.hermes/`)
- ZCode (`~/.zcode/cli/db/db.sqlite`)
- MiMoCode (`~/.local/share/mimocode/` 或 `~/Library/Application Support/mimocode/`)
- DevEco Code (`~/.local/share/deveco/`，Windows：`%LOCALAPPDATA%\deveco`)
- MiniMax Code (`~/.minimax/v2/`)
- OpenClaw (`~/.openclaw/`)
- Pi Coding Agent CLI (`~/.pi/agent/sessions/`)
- WorkBuddy (`~/.workbuddy/projects/`)
- CodeBuddy Code (`~/.codebuddy/projects/`)
- DeepSeek Harness (`~/.dsh/sessions/`)
- OpenCode (`~/.local/share/opencode/`)
- Qwen Code (`~/.qwen/`)
- Kimi Code (`${KIMI_CODE_HOME:-~/.kimi-code}/`，兼容旧版 `${KIMI_SHARE_DIR:-~/.kimi}/`)
- Muse Code (`${TOKEI_MUSE_DIR:-~/.local/share/muse}/sessions/`)
- Command Code (`${TOKEI_CMDCODE_DIR:-~/.commandcode}/projects/`)
- GitHub Copilot (`${TOKEI_COPILOT_DIR:-~/.copilot}/session-state/`)

## 停用同步

执行 `crontab -e`，只移除 Tokei 对应的同步行。请保留 `~/.tokei/` 下的历史账本和配置。停用同步不会删除私有仓库中已有的历史提交。
