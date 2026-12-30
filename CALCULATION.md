# Tokei 计算逻辑

Tokei 主要读取本地 AI 工具日志，统计 token 用量与成本。额度查询按工具使用本地日志或已有的本机登录态；需要联网的查询会明确标注并提供开关。

---

## 1. 数据源

| 工具 | 日志路径 | 格式 |
|------|---------|------|
| Claude Code | `~/.claude/projects/**/*.jsonl`，以及 [Claude Desktop](#claude-desktop) | 有日期和用量计数的助手回复 |
| Gemini / Antigravity CLI | `~/.gemini/antigravity-cli/conversations/*.db`、`~/.gemini/*/chats/session-*.json`、`${T3CODE_HOME:-~/.t3}/userdata/providers/antigravity/*/antigravity-acp/conversations/*.db`、Orca 应用数据目录下的 `agy-sessions/*/conversations/*.db` | SQLite (`gen_metadata` 与 `steps.metadata` protobuf) / JSON (`messages[].tokens`) |
| Grok Build CLI | `${GROK_HOME:-~/.grok}/logs/unified.jsonl`、`sessions/*/*/{summary,signals,usage}.json`、`agent-host*/sessions/*/usage.json` | 逐调用事件、会话指标和逐轮用量 |
| Grok Bot | `~/Library/Application Support/Grok Bot/sand-client-persistence/*.{blob,kblob}` | 会话快照，统计消息、响应、工具调用和时间 |
| Qoder Desktop | `~/Library/Application Support/Qoder/SharedClientCache/cache/db/local.db` | SQLite, `chat_message.token_info` / `model_info` |
| QoderWork | `~/Library/Application Support/QoderWork/data/agents.db` | SQLite, `messages.metadata` |
| Qoder CLI | `~/.qoder/projects/**/*.jsonl` | JSONL，按请求读取 Token、Credits 和耗时，文本量估算单列 |
| Qoder CN | `~/.qoder-cn/projects/**/*.jsonl` | 与 Qoder CLI 同格式同口径，单独成键 `qodercli_cn`；内置路由不落 token 时只记 Credits |
| Hermes | `~/.hermes/state.db` + `~/.hermes/profiles/*/state.db` | SQLite, `session_model_usage*` 用量表，回退 `sessions` 表 |
| OpenClaw | `~/.openclaw/state/openclaw.sqlite` + agent SQLite；兼容旧 JSONL | SQLite/JSONL 用量 + SQLite 任务 |
| Pi Coding Agent CLI | `~/.pi/agent/sessions/<project>/*.jsonl` | JSONL, `message.usage` |
| Prime Agent | `~/.prime/agent/sessions/*.jsonl` + `session-artifacts/**/**/*.jsonl` | JSONL, assistant `message.usage` |
| WorkBuddy | `~/.workbuddy/projects/<project>/*.jsonl` | JSONL, `message.usage` / `providerData.usage` |
| WorkBuddy Intl. | `~/.workbuddy-ai/projects/<project>/*.jsonl` | JSONL, `message.usage` / `providerData.usage` |
| CodeBuddy Code | `~/.codebuddy/projects/**/*.jsonl`（含主会话与 `subagents`） | JSONL, `message.usage` / `providerData.rawUsage` / `providerData.messageId` |
| DeepSeek Harness | `~/.dsh/sessions/**/session.jsonl.zstd` | 多帧 zstd JSONL，最终 `assistant/message.data.usage` |
| OpenCode | `~/.local/share/opencode/opencode.db`，旧版回退 `~/.local/share/opencode/storage/message/ses_*/msg_*.json` | SQLite/JSON, `tokens` + `cost` |
| Qwen Code | `${QWEN_RUNTIME_DIR:-~/.qwen}/usage/token-usage-*.jsonl` + `~/.qwen/usage_record.jsonl` | JSONL,逐请求记录 + 会话汇总 |
| 千问办公（QwenWork） | `~/.qwenworkcn/mcp-adaptor.config` + `.status.json` 文件元数据 + 官方桌面端 `127.0.0.1` MCP | JSON-RPC，`qw_query` / `qwenwork.usage`（默认关闭） |
| Kimi Code | `${KIMI_CODE_HOME:-~/.kimi-code}/sessions/*/*/agents/*/wire.jsonl`；兼容旧版 `${KIMI_SHARE_DIR:-~/.kimi}/sessions/*/*/wire.jsonl` | JSONL, protocol 1.5 `usage.record` / protocol 1 `StatusUpdate.token_usage` |
| Muse 桌面版（macOS） | `~/Library/Caches/com.meta.endo/HatchEmbedDurableCache/chat-main-transcript.json` | 主聊天已完成回复中的 `[usage]` 和客户端计时，默认关闭 |
| Muse Code | `${TOKEI_MUSE_DIR:-~/.local/share/muse}/sessions/*/*/*/session.jsonl` | JSONL, `model_completed` 事件 `usage` + `model` |
| Command Code | `${TOKEI_CMDCODE_DIR:-~/.commandcode}/projects/*/*.jsonl` | JSONL, assistant message 顶层 `usage` + `costUsd` |
| Reasonix | `~/.reasonix/stats/YYYY-MM-DD.jsonl` 或 Windows 的 `%APPDATA%/reasonix/stats/` | 本地每日用量记录 |
| TRAE Code CLI 2.0 | `~/.trae/cli/{sessions,archived_sessions}/` | rollout 文件中的 `event_msg / token_count` |
| GitHub Copilot | `${TOKEI_COPILOT_DIR:-~/.copilot}/session-state/*/events.jsonl`（兼容 SQLite `assistant_usage_events`） | JSONL, `session.shutdown` 的 `modelMetrics` + `totalPremiumRequests` |
| Kimi Code(额度) | `${KIMI_CODE_HOME:-~/.kimi-code}/credentials/kimi-code.json` → `api.kimi.com/coding/v1/usages` | 本机登录态只读查询，见 §5 |
| ZCode | `~/.zcode/cli/db/db.sqlite` | SQLite, `model_usage` Token 明细 |
| MiMoCode | `$XDG_DATA_HOME/mimocode/mimocode*.db`，macOS 使用 `~/Library/Application Support/mimocode/` | SQLite, OpenCode-compatible `message` 数据 |
| MiniMax Code | `~/.minimax/v2/sqlite/runtime-state.sqlite` + `~/.minimax/v2/observability/logs/runtime-*.log` | SQLite `local_runtime_token_usage` 四桶并列（input / output / cacheRead / cacheWrite）；库里无模型名，按 `turn_id` 关联日志 `llm_response_identifiers` 的 `model`，对上的结果按行号区间存进扫描缓存，日志轮转后不丢 |

---

## 2. Token 字段含义

不同工具的 API 返回口径不同,Tokei 统一为以下展示口径:

| 字段 | 含义 |
|------|------|
| `输入` | 非缓存输入 token(不含 cache_read) |
| `输出` | 输出 token |
| `缓存读` | 命中缓存的输入 token |
| `缓存写` | 写入缓存的输入 token |
| `推理` | 推理/思考 token(Codex reasoning, Gemini thoughts) |

### 各工具原始字段映射

**Claude Code** — `input_tokens` 仅包含非缓存输入:
- 输入 = `input_tokens`
- 输出 = `output_tokens`
- 缓存读 = `cache_read_input_tokens`
- 缓存写 = `cache_creation_input_tokens`

#### Claude Desktop

桌面端与 Claude Code 共用一张卡片。macOS 使用 `~/Library/Application Support/Claude`，
Windows 使用 Roaming 或 Local 下的 Claude 目录，Linux 使用 XDG 配置目录下的 Claude。
只读以下来源，使用已记录的 Token 计数，不启动 Claude，不请求网络或登录凭据。

- `local-agent-mode-sessions` 和 `claude-code-sessions` 中 `.claude/projects` 与
  `.claude/transcripts` 下的 JSONL 会话和子代理记录。跳过 `audit.jsonl`。
- `IndexedDB/https_claude.ai_0.indexeddb.leveldb` 中 `claude-conversation-store`
  的 `trees`。只解析当前有效的数据文件，按序列号处理覆盖和删除，缓存中不保存正文、
  会话标题、账号或组织字段。

仅合并有日期、稳定标识、模型和用量字段的助手回复。重复的流式片段取完整计数，
不叠加 `result.modelUsage` 累计快照。没有计数的聊天、没有日期的记录和无法解析的缓存
不进入统计。不会根据文本长度、文件修改时间或额度百分比推算历史。桌面端数据可能不完整。
已进入本机账本的历史仍会保留，清空本机源文件不会把这部分用量清零。

**Codex** — `input_tokens` 已包含缓存,`output_tokens` 已包含推理:
- 输入 = `input_tokens - cached_input_tokens`
- 输出 = `output_tokens`（含 `reasoning_output_tokens`）
- 缓存 = `cached_input_tokens`（`input_tokens` 的子集）
- 推理 = `reasoning_output_tokens`（`output_tokens` 的子集）
- 总量 = `input_tokens + output_tokens`（即 `total_tokens`）

新版日志读取 `token_usage_record.payload.usage`，按 `response_id` 去重；旧版
`event_msg/token_count` 仍兼容。双写时抵扣对应的旧快照，跨增量扫描保存待抵扣状态。
压缩上下文调用也计入；压缩后的上下文大小不当作一次调用用量。主卡片、Dashboard、
回顾及额度历史的 token 总量都不重复加缓存或推理字段。

当日用量变化时，Tokei 通常间隔 10 分钟写一次完整账本。如果 Codex 会话在两次写入之间
被清理，采集器会用上次已扫描、已去重的会话统计补记遗漏，主额度和 Reserve 分开保留。
同一会话的部分分页被清理或截断时，按响应 ID 补回已扫描的缺失用量。旧日志整页消失时，
只有已观察到分页、能确认同一会话的页位置且累计和增量计数完整，才会按页保留无 ID 记录。
缺少可靠证据的分叉回放不补记。原页恢复或移入归档后，以现存数据为准。
若同一响应改归主额度或 Reserve，会核对原来源再消除重复。
补录明细随来源保留 45 天，过期后保留每日合计。
会话和响应标识仅存哈希，补录明细不进入跨设备同步快照。未扫描过的调用无法从已删除的日志中恢复。

旧版 Codex 的分叉有时从父会话中途开始，开头只回放一到四条记录。采集器只在父子关系明确、
父会话里能逐条找到更早且连续的相同累计和增量计数、子会话后续用量能够衔接时去掉这段回放。
有独立响应 ID 的请求和其他会话中碰巧用量相同的请求照常统计。

部分旧的 `.jsonl.zst` 归档把子会话的所有请求写成同一时间。遇到原本整段被视为回放的记录，
采集器会核对父会话中唯一的分叉点、父子后续计数的分歧、各次增量是否连续，以及最终累计值。
仅恢复能核实的子会话新增部分。已有更完整的来源或每日记录时保留原值，不把新旧记录相加。
如果归档没有保留每次请求的具体时间，则无法据此还原逐小时分布。
对于已收拢的历史账本，若原有小时合计完整且四项计数都能覆盖现存日志，部分重扫会保留原有的 Token、模型归属、小时分布和速度样本。费用按下文的证据重新核对。

来源明细过期后，自动审查或分叉回放可能留在旧的每日合计中。只有原始请求仍在统计中，
并且回放恰好解释了输入、缓存、输出、推理、24 小时分布和各模型的全部差额，才会更正该日。
如还包含已清理的会话，或对账期间有其他进程改写该日，则保留原有记录。刷新不会重复扣减。

#### Codex 账号对账

用量卡片的「本机会话」统计所选日期内本机采到的会话和保留历史。「多设备会话」
表示有同步设备为这段时间贡献了 Token。5 小时、周和月的百分比来自额度读数，
不能用来反推 Token 数。Codex 个人资料中的累计值按当前账号统计，范围可能不同。

在仓库根目录可按需运行独立的只读脚本。第一条仅读取本机账本和上次卡片快照。
第二条需 macOS、Python 3.11+ 和已登录的 ChatGPT 内置 Codex。第三条适合已有
[Codex 官方账号用量响应](https://learn.chatgpt.com/docs/app-server#7-token-usage-chatgpt)的用户，
支持完整的 JSON 响应或其中的 `result` 对象，文件名也可用 `-` 从标准输入读取。

```sh
python3 scripts/codex_usage_audit.py
python3 scripts/codex_usage_audit.py --account
python3 scripts/codex_usage_audit.py --account-json usage.json --json
python3 scripts/codex_usage_audit.py --previous earlier-report.json
```

只有手动指定 `--account` 才会校验并启动 ChatGPT 内置的签名 CLI，通过标准输入输出
请求一次 `account/usage/read`。脚本不读取登录令牌、不创建会话、不在后台轮询，
也不会把账号读数写入 Tokei 账本或同步仓库。使用自定义服务、钥匙串凭据配置等环境时
请用离线方式。逐日数字会反映个人使用习惯，请勿公开完整输出或原始账号响应。

对账按本机普通用量加 Reserve 计算，不含同步设备。若本机卡片与账本的历史部分相符，
采用较新的当日用量。加 `--json` 可查看每日差额（账号减本机），单边缺失为 `null`。
账号日统计的边界可能与本机时区不同。首个有差异的共同日期仅供查找线索，
无法据此确定首次漏计时间。缺失的历史不会自动分摊或补写到某一天。

要检查本机读数有没有下降，`--previous` 接受同一设备早先的 `--json` 对账报告、
本机账本备份或含账本的同步快照。只比较两份记录中都有读数的日期，缺失日期单列。
输出的是用量所属日期。若要判断何时发生变化，需要比对变化前后的多份快照。
脚本不主动访问同步仓库。请在本机比较，避免分享含个人数据的快照。

Codex 的子代理和分叉 rollout 可能重放父任务历史。Tokei 使用 `session_meta.id`
识别当前会话,再从 `forked_from_id` 或
`source.subagent.thread_spawn.parent_thread_id` 找到父会话,并用
`total_token_usage + last_token_usage` 组成快照键扣除子会话开头复制的父会话前缀。
缺少父会话元数据时,只对较长的相同前缀做保守去重,避免把两个独立会话里偶然相同的
token 快照误删。

同一父任务下的 `codex-auto-review` 子会话有时会在任务开始前重放另一条审查的
`token_count`。只有第一页的首条通知没有响应 ID，且累计量和增量都与更早的兄弟会话
响应相符时，才检查是否重放。如果有后续请求，它的累计量减去本次增量必须接上这条快照。
如果只有一条记录，累计量必须与增量不同。独立的响应 ID 各算一次。已失去来源明细的旧账
保留原合计。

**Gemini CLI** — `tokens.input` 已包含缓存:
- 输入 = `tokens.input - tokens.cached`
- 输出 = `tokens.output`
- 缓存 = `tokens.cached`
- 思考 = `tokens.thoughts`

**Hermes** — 字段独立,与 Claude 一致:
- 输入 = `input_tokens`
- 输出 = `output_tokens`
- 缓存读 = `cache_read_tokens`
- 缓存写 = `cache_write_tokens`
- 推理 = `reasoning_tokens`

优先合并 `session_model_usage` 与升级中断时保留的 `session_model_usage_v21`，按会话、模型、
计费端点和任务维度去重；主循环明细不存在时才回退 `sessions` 汇总。这样既包含 0.19 新增的
审批、标题生成等辅助调用，也保留已删除会话留下的历史用量；会话数仍以 `sessions` 中
可见的会话为准，避免把内部清理记录重复算作对话。

**OpenCode** — 字段独立:
- 输入 = `tokens.input`
- 输出 = `tokens.output`
- 缓存读 = `tokens.cache.read`
- 缓存写 = `tokens.cache.write`
- 推理 = `tokens.reasoning`

**Pi Coding Agent CLI** — 字段独立,与 OpenCode 展示口径一致:
- 输入 = `usage.input`
- 输出 = `usage.output`
- 缓存读 = `usage.cacheRead`
- 缓存写 = `usage.cacheWrite`
- 推理 = `usage.reasoning`(如果存在)
- 成本 = `usage.cost.total`(优先使用)
- `pi_session_dirs` 中的额外目录和 Pi / oh-my-pi 默认目录一起扫描。重叠路径只读取一次。会话 ID 相同且文件内容完全相同或一份是另一份的完整前缀时，只统计较长的一份。内容不同的分片保留各自的用量。

**Qoder CLI 与 Qoder CN**

- 优先按用量记录、回复里明确写出的模型归类。回复只写 Auto 或没有型号时，采用当时的 `runtime-config.model`。这个值代表用户所选的路由，未必能识别后端实际模型。仅记录 Auto 的请求仍归为 Auto。
- 流式回复补齐请求 ID、模型或 Credits 时合并原请求。Token 取最完整的一份，Credits 取最大读数。
- 两个版本的额外目录分别使用 `qodercli_session_dirs` 和 `qodercli_cn_session_dirs`。各版本和原有目录共用各自的请求索引，重复的请求 ID 只计一次。

**DeepSeek Harness** — 底层字段互斥保存，卡片主口径与 Harness 自身一致:
- 输入 = `inputTokens + cacheReadTokens + cacheWriteTokens`
- 输出 = `outputTokens`（已包含 `reasoningTokens`）
- 缓存读、缓存写、推理作为输入/输出的组成明细展示
- 总量 = 输入 + 输出
- `deepseek-official` 路由固定采用 DeepSeek 官方直连价，不受 OpenRouter 价格更新影响
- 官方直连使用人民币原价，按下文历史切点和峰谷时段计费；第三方保留渠道价格

**Kimi Code**

默认读取 CLI 新旧目录，以及 Kimi 桌面端应用数据目录下的
`kimi-desktop/daimon-share/daimon/runtime/kimi-code/home/sessions`。
macOS 从 `~/Library/Application Support` 查找，Windows 从 `%APPDATA%` 查找，
Linux 使用 `$XDG_CONFIG_HOME` 或 `~/.config`。指定自定义 Kimi 根目录后仅扫描该目录。
桌面端只参与用量统计，额度仍使用 CLI 登录态。
同一会话、同一 Agent 的重复记录只计一次，两份日志各自新增的记录都保留。
- protocol 1.5 输入 = `usage.inputOther`
- protocol 1.5 输出 = `usage.output`
- protocol 1.5 缓存读 = `usage.inputCacheRead`
- protocol 1.5 缓存写 = `usage.inputCacheCreation`
- protocol 1 使用对应的 `token_usage.input_other`、`output`、`input_cache_read`、`input_cache_creation`

protocol 1.5 为每个 Agent 单独保存 `agents/<agent>/wire.jsonl`。Tokei 扫描全部 Agent wire，
但使用 `state.json.id` 将它们归并为同一会话，并从 `state.json.cwd` 获取项目。旧 protocol 1
仍递归展开主 wire 中的 `SubagentEvent`，且不扫描旧 `session/subagents`，避免重复。
新格式提供权威 `model`，可展示模型明细；两种格式都不持久化实际成本，因此 Kimi Code
卡片不展示推测的 API 成本。

每条去重后有用量的 `usage.record` 计一次模型调用，包含上下文压缩。
所选范围内的用量都能对应到模型调用时，卡片会显示调用总次数。
同一个 Agent 的 `step.end` 和紧随其后的 `usage.record` 必须在 1 秒内、用量字段完全相同且
属于 `turn`，前者只补充指标。工具调用按同一轮、同一步的 `stepUuid` 匹配，按 `toolCallId` 去重。

平均输出速度用有效样本的输出 Token 之和除以 `llmServerDecodeMs` 总秒数。
TTFT 取这些样本中有效的 `llmFirstTokenLatencyMs` 中位数。首字等待和工具执行不计入解码时间。
没有配对计时的调用仍计入用量。异常耗时和异常速度按通用规则过滤。

**Muse 桌面版**（与 Muse Code 分开）

- 在 Tokei 启用 Muse，再到 Muse 主聊天发送 `/usage on`。只计入回复末尾 `source=provider` 的 `context_tokens + response_tokens`。上下文可能包含前面多轮内容，每次请求按 Muse 回报的数字单独计入。
- 根据 Muse 对 `/usage on`、`/usage off` 的确认、`/status` 的 usage 字段和有效回复判断最近一次开关状态。按主聊天来源的散列值分别保存，重新加载历史或缓存滚动不会让已经确认的开关失效。指令本身不计入 Token。
- 本机按消息 ID 的散列值去重，历史库保留统计字段和时间，不保存聊天正文，不参加设备同步。Muse 的近期缓存滚动清理后，已采集的明细仍可查询。开启前没有明细或两次采集之间已被清理的回复无法回填。单独展示的 `/status` 累计快照不参与分时汇总。
- 平均输出速度为有效回复的输出 Token 总数除以这些回复从首个到末个 Token 的接收总秒数。排除少于 20 Token、时长不超过 0.2 秒或超过 30 分钟、超过 3,000 tok/s、时序异常及明显缓冲的样本。首字延迟单独按发送至首次接收的有效时间取中位数。
- 采集只读取本机主聊天缓存，无需控制 Muse 窗口。上下文占用比例和累计 Token 都不能换算成订阅剩余额度。

**Muse Code** — `model_completed` 事件字段独立，与 Codex 同口径:
- 输入 = `usage.input_tokens - usage.cached_tokens`（`input_tokens` 已包含缓存）
- 输出 = `usage.output_tokens`
- 缓存读 = `usage.cached_tokens`（与 `cache_read_tokens` 一致）
- 缓存写 = `usage.cache_write_tokens`
- 推理 = `usage.reasoning_tokens`（视为输出子集展示）
- 模型 = 事件自带 `model`（如 `muse-spark-1.3-contributor`），`same-as-main` 时回退到
  同 run 的 `run.model.configured`；`muse-*` 按 `meta/muse-*` 查价格表估算成本

只读取 `model_completed` 用量事件，按 `source_run_record_id` 去重；`goal_usage_attribution`
是归因账本，不重复计入。项目取自 `runtime.session.metadata` 的 `workspace_root`，
时刻取自记录的 `recorded_at`（微秒）。

**Reasonix 和 TRAE Code CLI**

- 两者按事件的带时区时间归到本地日期。输入拆为未命中、缓存读和缓存写，输出拆为普通输出和推理，每个 Token 只加一次。仅统计有相符计数的记录，不按文本长度估算。未提供耗时的记录不显示速率。
- Reasonix 依次使用 `REASONIX_STATE_HOME`、`REASONIX_HOME` 或平台默认目录下的 `stats/`。[字段定义](https://github.com/esengine/DeepSeek-Reasonix/blob/cd20bb50be3b1eac5fad0648373a158c35767ae4/internal/state/stats/record.go)中，缓存写入属于未命中输入，计费倍率不会增加 Token。排除回合标记、仅记失败次数的行、标明估算的行和分项无法核对的行。调用次数仅涵盖有用量的行，旧格式每行按一次调用。统计文件没有会话 ID，因此不显示会话数。
- TRAE Code CLI 2.0 只计 [rollout 示例](https://github.com/Javis603/token-monitor/issues/347) 中的 `last_token_usage`。累计数仅用于识别同一会话的重复更新。缺少单次计数时不把会话累计量算到当天。归档和活动目录的同一会话只保留一份。不读取桌面端数据库或登录凭据。
- 如果启动 Tokei 的进程设置了 [`TRAECLI_HOME`](https://docs.trae.cn/cli_troubleshooting?lang=zh)，改从该本机目录的 `sessions` 和 `archived_sessions` 读取。拒绝相对路径、UNC 共享及已知的 Codex 会话根目录。
- 费用按 Tokei 的公开 API 价格估算，无法据此推算订阅账单或 TRAE 点数。仅保留日汇总、小时分布、模型和去重所需的标识，原文件清理后由本地账本保留历史用量。

**Command Code** — 各 token 字段是独立桶:
- 输入 = `usage.inputTokens`
- 输出 = `usage.outputTokens`
- 缓存读 = `usage.cacheReadTokens`
- 缓存写 = `usage.cacheWriteTokens`
- 成本 = `usage.costUsd`（仅接受有限非负值，直接采用不估算）

只读取真实会话转录中的 assistant `usage`，跳过 checkpoints、prompts 与 hooks audit
sidecar，并按消息身份与时刻跨文件去重。兼容顶层和嵌套消息结构，项目取自 session
记录的 `cwd`，时刻取自 `timestamp`（ISO 8601，兼容 `Z` 后缀）。

**GitHub Copilot** — 先按物理路径解析 SQLite/JSONL 来源，合并符号链接别名，避免同一文件被重复扫描。
SQLite 中解析成功且时间有效的用量行所包含的全部非空会话 ID（跨所有日期的 `day.sessions`）为权威覆盖集合；
该集合中的会话只采用数据库用量，JSONL 仅补充集合外的会话。无效时间的数据库行不遮蔽 JSONL；
不按时间接近或 token 数值推测是否重叠，也不只取数据库第一条会话。
这项优先级适用于整个 JSONL 会话，数据库已覆盖的会话不会额外叠加 JSONL 的 Premium Requests。

对仍需 JSONL 补充的会话，优先读取 `session.shutdown` 的 `modelMetrics`（会话级汇总）。
同一会话已有可用模型汇总时，忽略所有文件中的 generic 请求明细，避免汇总和明细重复计算；
缺少可用汇总时，兼容顶层或 `data.usage`、顶层 token 字段以及旧版嵌套 `usage.input`。

根据 [GitHub 官方 Streaming session events 的 assistant.usage 定义](https://docs.github.com/en/copilot/how-tos/copilot-sdk/features/streaming-events#assistantusage)，
`reasoningTokens` 已确认是 `outputTokens` 的子集，`outputTokens` 包含全部输出：
- 推理 = `min(max(rawReason, 0), max(rawOutput, 0))`。
- 非推理输出 `out` = `max(rawOutput, 0) - reason`，已知 token 总量及本地输出吞吐 = `out + reason`。
- `coverage = "output_only"`：卡片、概览、分享均标注 Output only，仅展示输出、推理、会话、模型和 Premium Requests。
- Premium Requests = `totalPremiumRequests`，单列展示，不推算剩余额度。
- 输入、缓存读/写和完整 API 成本暂缓展示、统计；规范化 `in/cr/cw/cost` 使用结构兼容的 0 占位，UI 省略这些未知单元格。
- 原始输入/缓存数只保存在缓存 `_reported_in/_reported_cr/_reported_cw` 数字元数据，不进入公开 canonical token、成本、模型或项目总量。
- shutdown、generic、SQLite、账本、模型与项目采用同一已知输出口径；不按模型价格推算完整 API 费用。

输入与缓存读/写的包含关系仍待 runtime owner 确认，见
[SDK issue #2834](https://github.com/github/copilot-sdk/issues/2834) 和
[SDK PR #2837](https://github.com/github/copilot-sdk/pull/2837)。不从输入扣减缓存，也不相加呈现未经核实的完整 token 总量。
`reasoningTokens` 属于输出的关系已有上述官方文档确认。例如原始 input100/output20/reason7，规范化 out13/reason7，
已知总量20，Premium Requests 独立；该输出指标不声称覆盖输入或精确账单。

汇总按 `session.start.startTime`（或 shutdown 的 `sessionStartTime`）归日；fallback 按每条记录自身
的 timestamp/startTime/createdAt/created_at 归日。会话和项目保留各条记录的 ID、cwd/workspace/gitRoot，
缺失时回退到会话元数据。只缓存用量与身份/时间元数据，不缓存对话正文。

镜像优先按会话内稳定事件/请求 ID 合并。缺 ID 但有事件时刻时，按时刻、项目和规范化用量匹配镜像，
同一文件内的重复出现次数保留；不同时间的分段会合并。仅无 ID 且无事件时刻的记录使用同会话
最完整文件作为兜底，此类无身份的分段仍无法可靠区分。SQLite 缓存同时检查 WAL，并保留项目/会话归属。
计量版本递增后，仍有原日志的日期通过既有账本版本迁移规则重算；原日志已清理的历史日期保留输出记录并迁移到相同已知输出口径，移除模糊输入/缓存及成本贡献。数据库与 JSONL 去重升级会重算仍有源日志的日期；日志已清理的存档无法重新辨认过往跨来源重复。

**Prime Agent** — Usage 字段与 Pi Coding Agent 一致:
- 输入 = `usage.input`
- 输出 = `usage.output`
- 缓存读 = `usage.cacheRead`
- 缓存写 = `usage.cacheWrite`
- 推理 = `usage.reasoning`（通常没有，按 0 处理）
- 成本 = `usage.cost.total`，缺失时按价格表估算

只读取 assistant message 的逐次 usage；`child_usage_attributed` 是父会话聚合 bookkeeping，不重复计入。RLM 子代理日志按独立 session 参与统计。

**Qwen Code** — `inputTokens` 已包含缓存,`thoughtsTokens` 独立:
- 输入 = `inputTokens - cachedTokens`
- 输出 = `outputTokens`
- 缓存读 = `cachedTokens`
- 思考 = `thoughtsTokens`
- 总量 = `inputTokens + outputTokens + thoughtsTokens`

Tokei 优先读取逐请求日志以获得进行中会话和小时分布。旧版 `usage_record.jsonl`
按 `sessionId` 取最后一份快照,用于补齐逐请求日志出现前的历史。同一会话同时存在两种来源时,
保留逐请求记录，并按模型补入汇总中尚未覆盖的余额，避免部分逐请求日志遮蔽完整历史。
余额归于汇总日期，不伪造缺失请求的小时；缓存明细不完整时仍保持输入总量不重复。

### 持久账本与日志清理

Codex、Claude、OpenClaw、Pi、Prime Agent、WorkBuddy、DeepSeek Harness、Qwen Code、
Kimi Code 按可识别来源保存日快照。同日旧会话日志消失后，保留旧来源，再累计新来源；
同一来源的重复扫描不重复加总。Codex 无现存日志时仍从账本提供历史，Dashboard 和回顾
同时使用保留的模型及小时明细。来源标识以散列保存，并发保存合并来源，解析口径升级
可替换对应来源的旧快照。

旧版仅有日汇总的账本保留无法归属的余额，不把旧日总量与当前日志直接相加。
旧模型明细与余额不一致时归入 `unknown`；旧小时明细超过余额时不继续使用该小时分布，
保留有可靠时间戳的新记录。因此旧历史的小时合计可能小于总量，而不会伪造归属。
升级前已删除且未留存的调用无法重建；同一来源内部被截断、以及仅有数据库日汇总的
扫描器，仍无法凭日总量推断所有缺失事件。账本保护不是供应商逐请求账单的完整核销。

**Grok Build** — `unified.jsonl` 中每条带 token 字段的 `shell.turn.inference_done` 代表一次模型调用：
- 输入 = `prompt_tokens - cached_prompt_tokens`
- 缓存读 = `cached_prompt_tokens`
- 输出 = `completion_tokens - reasoning_tokens`
- 推理 = `reasoning_tokens`
- 总量 = 输入 + 缓存读 + 输出 + 推理

记录按自身 `ts` 归入日期和小时，并通过 `sid` 关联 `summary.json` 中的模型与项目路径。
新版会话的 `usage.json` 按轮保存输入、输出、缓存读写、推理和模型。缓存读写从输入中扣除，
推理从输出中扣除，各项合计为总量；完整的逐调用日志与逐轮汇总只取一份。
分模型次数使用逐调用日志或逐轮记录中的 `modelCalls`。
仅有轮次结束时间时不计算速率。日志轮转、扫描缓存重建后，
只有各模型用量、调用次数、轮次和小时分布仍相符，才沿用账本内的历史计时和估算标记。
Grok Build 账号卡按独立的账号用量事件统计请求数，带 ID 的重复事件仅计一次。
账号用量单列，避免与本机 CLI 重复计入总量。
旧版 `inference_done` 没有 token 字段，只在卡片中降级展示上下文快照；上下文快照不会计入
Dashboard、Wrapped 或项目 token 总量。

**Grok Bot** — 同一 `requestId` 下可能连续写入多条流式 `send-message` 事件，响应次数按
`requestId` 去重；用户消息按稳定 entry id 去重。多个持久化键保存同一份 transcript 时，
再按首尾 entry 边界去重。当前快照没有 Token、模型或成本字段，这三项保持未知，文本长度
不会参与 Token 估算。

**Qoder Desktop（IDE）** 从本机 `chat_message.token_info` 汇总输入、输出和缓存，缓存计入输入一次。
单独授权后，成员积分取 Qoder 组织账单中来源为 `IDE` 的折后 `credits`，同一事件只计一次。
该成员跨设备的实扣积分只在本机卡片显示，和 CLI、QoderWork 及美元估算分开。
未配置时不查询组织账单。详见[口径和配置](docs/qoder-ide-credits.md)。

**OpenClaw** — 新版从 `state/openclaw.sqlite` 的 `agent_databases` 动态发现每个 agent 的
`openclaw-agent.sqlite`，只读取 `transcript_events.event_json` 中 role 为 assistant 且带
`message.usage` 的原始事件。输入、输出、缓存读写、推理和成本分别使用
`input` / `output` / `cacheRead` / `cacheWrite` / `reasoningTokens` / `cost`；日期以事件时间为准，
模型依次使用 `message.responseModel`、`message.model` 和 `session_windows.model`。未知模型保留原名且
不套用其他模型价格。

旧版 `agents/*/sessions/*.jsonl` 继续兼容；SQLite 与 JSONL 中相同 session 只保留记录更完整的一份，
`.trajectory.jsonl`、全文索引和非 usage 事件不参与统计。`state/openclaw.sqlite` 的 `task_runs`
仍提供任务状态，旧版 `~/.openclaw/tasks/runs.sqlite` 作为任务统计回退。

**CodeBuddy Code** — `message.usage.input_tokens` 与 `providerData.rawUsage.prompt_tokens` 包含缓存输入:
- 输入 = prompt 总量 - `cache_read_input_tokens` - `prompt_cache_write_tokens`
- 输出 = `output_tokens` / `completion_tokens`（`completion_thinking_tokens` 已包含在输出中）
- 缓存读 = `cache_read_input_tokens` / `prompt_cache_hit_tokens`
- 缓存写 = `cache_creation_input_tokens` / `prompt_cache_write_tokens`
- Credit = `providerData.rawUsage.credit`，按模型调用累计，不换算成美元
- 去重优先使用 `sessionId + providerData.messageId`，回退 entry `id`；`conversationRequestId` 只作轮次关联，不能作为去重键
- 主会话和 `subagents` 都参与统计；`traces`、`logs`、auth 和 transcript 正文不作为数据源

---

## 3. 缓存命中率

两种公式,取决于 `input` 是否包含缓存:

### Claude / Grok Build / Hermes / Pi / WorkBuddy / WorkBuddy Intl. / CodeBuddy / OpenCode / Qwen Code(input 不含缓存)

```
hit% = cache_read / (cache_read + cache_write + input) × 100
```

分母是全部输入 token(缓存读 + 缓存写 + 非缓存输入)。

### Codex / Gemini(input 已含缓存)

```
hit% = cached / input × 100
```

`input` 本身已包含 `cached`,所以直接用 `cached / input`。

---

## 4. 成本估算

### 定价来源

```
优先级: 用户自定义价格 > OpenAI 已核实价格 > 内置修正 > pricing.json > _DEFAULT_PRICES(内置兜底)
```

- `pricing.json` — 从 OpenRouter API 同步(`--update-prices`),每 1M token 美元单价
- `pricing_overrides.json` — 本地修正(write1h 价格、别名、缺漏),更新不覆盖
- `_DEFAULT_PRICES` — 内置硬编码,离线兜底

### DeepSeek 官方 API 人民币潮汐价格

DeepSeek Harness 的 `provider=deepseek-official`，以及 OpenCode 明确记录的 `providerID=deepseek` / `deepseek-official`，按请求时间使用官方人民币价格。未知渠道不凭模型名推断为官方；OpenRouter 等第三方继续使用其渠道价格。

下表单位均为 **人民币 / 百万 token**，每格按缓存命中输入 / 缓存未命中输入 / 输出排列：

| 生效时间（北京时间） | Flash 非高峰 | Flash 高峰 | Pro 非高峰 | Pro 高峰 |
|---|---|---|---|---|
| 2026-08-17 00:00 之前 | 0.02 / 1 / 2 | 同左 | 0.025 / 3 / 6 | 同左 |
| 2026-08-17 00:00 起 | 0.05 / 1.5 / 4.5 | 0.10 / 3 / 9 | 0.15 / 4.5 / 13.5 | 0.30 / 9 / 27 |
| 2026-09-10 12:00 起 | 0.02 / 1 / 4 | 0.04 / 2 / 8 | 不变 | 不变 |

- 高峰为北京时间周一至周五 09:00–12:00、14:00–18:00，其余时段为非高峰。
- Flash 兼容 `deepseek-flash`、`deepseek-v4.1-flash`、旧 V4 Flash 和 vision-exp 名称；Pro 不在 9 月 14 日切换为 Flash。
- 价格来自[官方人民币表](https://api-docs.deepseek.com/zh-cn/quick_start/pricing/)，新切点依据[9 月 10 日公告](https://www.deepseek.com/en/news/deepseek-v4-1-flash/)。历史表独立保留，不用新价反算旧调用。
- `cost` 始终表示美元，`cost_cny` 表示人民币。官方人民币费用不再重复计入美元字段；汇总、明细、分享图和同步按币种分别累计，没有汇率换算。macOS 回顾和年度小票的美元展示规则见第 8 节。
- Harness 与 OpenCode 的计费缓存版本升级，仍有原始日志的记录重新核算。仅剩旧账本且无法确认渠道和请求时间的历史费用保留原美元记录，不猜测兑换或重新定价。
- 聚合行可能包含同模型的官方与第三方调用，保留两币种金额，不以聚合 token 重算。此类行不展示可能误导的渠道单价。
- 其他工具仍保留各自日志/渠道计价路径；缺乏官方渠道身份的记录不会强制改为人民币。

### 模型名归一化

本地模型名 → OpenRouter canonical ID:
- `claude-opus-4-8` → `anthropic/claude-opus-4.8`
- `gpt-5.5` → `openai/gpt-5.5`
- `gemini-3.5-flash` → `google/gemini-3.5-flash`
- `:free` / `-free` 后缀去除,按基础价计算
- 未知模型按 `anthropic/claude-opus-4.8` 兜底(偏保守)

### Claude Code 成本公式

```
cost = input/1M × price_in
     + output/1M × price_out
     + cache_read/1M × price_cache_read
     + write_cost

write_cost:
  如果 API 返回 cache_creation.ephemeral_5m/1h 分档:
    = ephemeral_5m/1M × write5m_price + ephemeral_1h/1M × write1h_price
  否则:
    = cache_write/1M × write5m_price
```

### Claude Code 侧调用（cost-state）

Claude Code 的部分辅助调用没有单独的 `type=assistant` 用量行，例如 Haiku 处理网页搜索和读取、主模型压缩上下文。

会话结束时，Claude Code 将这些用量写入 `cost-state` 的 `modelUsage`，按模型保存整个会话的 Token、缓存档位、搜索次数和估算费用。续聊时从上次记录恢复后继续累加。

Tokei 将每行 `cost-state` 换算成一段用量。

```
本段增量 = 本次累计值 − 该模型上次报告的累计值
本段已记 = 该模型两次报告之间的 assistant 消息用量（主会话按行号，子代理按时间）
侧调用   = max(0, 本段增量 − 本段已记)，逐个模型、逐个字段
成本     = 按价格表计 Token + 搜索次数 × $0.01（消息和侧调用分别计入）
```

- 同一会话的 `subagents/` 目录包含任意深度的子代理日志，包括 `subagents/workflows/<id>/agent-*.jsonl`。子代理消息按请求时间归日，主会话结算时只补差额。
- 子代理日志晚到时，已核实的子代理用量可以抵扣此前推算的主会话用量。清理子代理日志后，本机账本仍按原请求日期保留用量，同一笔结算不会再次补记。结算核对信息只随本地来源明细保留，不进入同步快照。
- 同一消息先按请求 ID 合并流式记录，再处理子代理重放和桌面镜像。不同请求 ID 的主会话回复各计一次。同一消息已有多个明确请求时，缺少请求 ID 的桌面镜像不再另计。
- 恢复或分叉会话会把原会话的请求原样复制到新日志。消息 ID、请求 ID、绝对时刻和用量计数都相同的主会话副本只计一次，归路径最小的日志。结果与扫描顺序、扫描时的时区无关，也不随网关路由回填的先后变化：归属只看路径，计费采用已解析出实际模型的那条记录。请求所在的日期和小时沿用首次入账时的时区。桌面镜像、子代理重放和缺少任一 ID 的记录不按副本转交，仍按上一条处理。
- 副本晚于原日志出现时，原来源当天已入账的用量只在可核对时调低。来源明细为每天保存一个摘要：该日志当天请求的条数和哈希（由请求标识、时刻和计费计数算出，不含对话内容、路径和模型名）、其中未入账的位置，以及已入账请求的 Token 数。调低须同时满足以下条件，对账和加锁落盘时各核对一次，拿不到账本锁时不转交：
  - 日志中对应的前缀与摘要完全一致。
  - 原先入账的每条请求要么仍归该来源，要么已由等价副本的新归属入账。此前已转出的请求、此后追加的请求都不能抵扣其他减少。
  - 请求以外的部分（推算的侧调用）没有减少，新核实的子代理用量除外。
  - 接收来源在同一次合并中入账，并且扣除新收到的 Token 后仍符合原有入账规则，收到的副本不能抵扣接收来源自身减少的用量。接收来源自己的摘要已证明此前入账过的请求不算新收到。除了这种已核实的重复入账，涉及的各来源合计不会因转交而减少。
  - 不含 Token 的请求（例如只记录搜索次数）随同一份核对一起转交，原来源的费用同时清除。
- 摘要对不上（日志被改写或截断，或摘要本身无法读取）只排除转交，这类来源不会因副本被调低。原有的高水位规则照常适用：来源自身的用量高于原记录时仍会更新。升级前写入的记录没有摘要：只有日志保留自己的副本、并扣除其他同类记录暂留的副本后，用量与原记录完全一致（各 Token 字段、小时分布、分模型用量和搜索次数），且不会让任何来源减少时，才先留在原来源。双方的摘要记下各自实际持有的请求，逐级复制的副本因此可以一并处理，下一轮扫描再转交。两条升级前的记录各自都能完整对上同一请求时，无法判断是重复入账还是另有已清理的用量，保留原样，升级前已经重复入账的部分不会自动回收。
- 适用范围：来源明细保留期内（45 天）且原日志仍在。不同目录下的同名日志共用一个来源标识，对这类来源不保证转交。转交完成后如果删除了新归属的日志，原日志会按现有账本规则重新入账，由此产生的重复不在本规则处理范围内。
- 摘要与转交核对信息只随本地来源明细保留，不计入合计，不进入同步快照。
- 某次结算缺少整个模型时，保留它上次的累计值和此后已记的消息用量，等该模型再次出现时一起扣除。已报告的模型计数回落时，仍按新一轮计数处理，清空上一轮的待扣用量。
- 仅出现在结算记录中的模型也沿用现有名称归并规则，Token 数相同不足以认定是同一模型。
- 每段按模型生成事件，以本段最后一条带时间戳的记录归日。缓存写先扣除消息已记录的 5 分钟和 1 小时用量，再对剩余部分计价。
- 长提示费率取决于单次请求。对有长提示费率的模型，侧调用优先用 Claude Code 的有效 `costUSD` 增量扣除消息费用，缺少有效差值时按基础费率估算。
- 账本沿用主会话文件的来源标识，重复结算行的增量为 0。
- 「按模型」的搜索次数来自 `cost-state` 和消息里的 `web_search_requests`，按上述规则去重。网页读取次数只来自模型消息的 `web_fetch_requests`。仅记录工具调用和结果的 WebFetch 日志无法归属到处理网页的模型。
- 会话还没结束（没有 cost-state）时看不到侧调用，结束后下一轮扫描补上。
- 实测：`claude-haiku-5-5` 输入 14,092 / 输出 680 / 搜索 1 次，按此口径算得 $0.0117492，与 Claude Code 记录的 `costUSD` 完全一致。

缓存写入价格两档:
- `write5m` = OpenRouter 的 `cache_write` 价(5 分钟 TTL)
- `write1h` = Anthropic 为 `2 × input_price`(1 小时 TTL)

### Codex 成本公式

```
cost = (input - cached)/1M × price_in
     + cached/1M × price_cache_read
     + output/1M × price_out
```

每个请求单独选价。优先使用用量记录中的 `service_tier`，否则取同一线程之前最近一次
`thread_settings_applied` 中的 `thread_settings.service_tier`。其中 `priority` 和
`fast` 对应 Fast，`ultrafast` 对应 Ultrafast，`default` 和 `standard` 对应 Standard。
缺失或无法识别的速度标为「速度未知」，按基础价估算。不会用当前配置或生成速度推算历史设置。
所选速度只用于估算 API 等价费用，服务端实际处理档位和订阅扣费可能不同。

按单次请求的完整输入量（含缓存）判断长上下文，优先采用该档位的官方阈值和单价。
没有对应的加速价时使用基础价，用户自定义价格优先。官方表中只有统一价格的模型不额外加价。缺少官方分档数据时沿用离线估算规则，
即输入超过 272K 时输入和缓存读单价乘以 2，输出单价乘以 1.5。Luna Reserve 单独计价。

macOS 和 Windows 版展开「按模型」后，单一档位显示速度和请求数，多个档位按行列出请求数与费用。
色条按请求数分段，斜纹表示长上下文。没有请求数的记录不参与分段。
悬停或用键盘聚焦可查看单价，点击或按回车、空格可固定，按 Esc 关闭。
Windows 版在当前窗口内显示价格浮层，左右空间不足时改在上方或下方显示。
极小窗口中，如果完整价目表会遮挡当前行，浮层只显示当前档位。按 Esc 先关闭浮层，再按一次收起快捷面板。
采集器 revision 38 会在长上下文档位附上计价阈值，旧快照缺少阈值时不显示该提示。
Codex 重读可用日志时按请求核算速度档和长上下文。历史账本保留了更多 Token 时，复核同一计量版本的每日计数、各模型明细和已知请求覆盖量。能核实的请求只计一次，剩余部分按模型的普通短上下文单价估算，缓存读取单独计价，推理不再重复加入输出。不会用全天输入判断单次请求是否超出长上下文阈值，也不会给缺失明细补造速度或请求数。

少数旧账本把部分已知模型的 Token 记在 `unknown`。仅在该余额足以解释全部差额时，通过这部分估价对齐费用，保留原始归属。日志全部消失、已知请求覆盖量变少、单位或明细无法核对时沿用原账本。重算落盘前会再次核对旧记录，避免覆盖同时写入的新用量。卡片、数据面板和年度回顾共用每日记录，金额是 API 估价。

Codex、Claude Code 和 ZCode 经 Magpie 请求 `group/…` 时，Tokei 只在本机按路由组核对
`~/.config/magpie/usage.jsonl`。Codex 按会话和响应 ID 摘要匹配；Claude Code 优先采用
消息里的 `responseModel`，否则按响应 ID 摘要和会话回填；ZCode 没有响应 ID，按会话、
请求起止时间窗（前后各放宽 5 秒）和完全一致的输出 / 缓存读 token 匹配。
一条网关记录落入多个相同条件的 ZCode 调用时跳过。网关明确标记为其他工具、失败或转发的请求不参与匹配。
Codex 和 Claude Code 没有会话标识时，仅接受能唯一匹配的结果，
冲突或候选不唯一时不猜。首次查找最多读取最近 16 MiB，日志追加时只读增量和少量重叠记录。
匹配到价目表中的实际模型后按该模型和请求档位估算费用。缺记录、冲突或模型未识别时仍保留 Token，
显示「路由模型未识别」，`group/…` 不套用兜底模型单价，该部分不计入估算费用。
日志轮转不会清除已经确认的历史归属。

### Gemini CLI 与 Antigravity 成本公式

```
cost = non_cached_input/1M × price_in
     + cached/1M × price_cache_read
     + (output + thoughts)/1M × price_out
```

思考 token 按输出价计费。

Antigravity 的常规生成用量来自 `gen_metadata`。上下文压缩（`step_type = 23`）还会单独写入 `steps.metadata`。Tokei 只解析元数据中的用量、时间与模型标识，跳过普通步骤中重复的用量。压缩调用没有可靠的流式计时，不计入平均输出速度和首字延迟。模型编号只在同一会话库内匹配，归属不明确时保留 Token，费用和分额度池的统计不做推断。

Antigravity 的部分日志名称需要映射到实际模型。

| 日志模型 | API 价格参照 | 输入 / 输出 / 缓存读（美元 / 百万 token） |
| --- | --- | --- |
| `gemini-pro-orchestrator-g1-pro` / `gemini-pro-orchestrator-argon` | Gemini 4 Argon | 4 / 20 / 0.20 |
| `gemini-pro-orchestrator` | Gemini 4 Carbon | 4 / 20 / 0.20 |
| `gemini-pro-orchestrator-neon` | Gemini 4 Neon | 3 / 15 / 0.15 |
| `gemini-flash-worker-agy` | Gemini 4 Hydrogen | 1.5 / 7.5 / 0.075 |
| `gemini-4-helium` | [Gemini Helium](https://aistudio.google.com/docs/pricing#gemini-helium) | 1.5 / 7.5 / 0.075 |

直接使用这些 Gemini 模型时，思考档位归入各自的基础模型。已知型号的 `-control`、`-trial` 和单字母实验后缀沿用基础型号的标准价，例如 `gemini-4-neon-control` 参照 [Gemini Neon](https://aistudio.google.com/docs/pricing#gemini-4-neon)。精确单价和自定义映射优先。Claude Opus 5.5 和 Sonnet 5.5 也按基础模型汇总，输入、输出和缓存读分别为 4 / 20 / 0.20 和 2 / 10 / 0.10 美元每百万 Token。

旧账本会按当前 API 等价价格更新上述模型的成本，同时保留 Token、计时与其他模型记录。订阅额度及实际扣款以服务方为准。Neon 和 Helium 的标准价于 2026-12-26 核对，其他价格沿用 2026-12-07 的记录。[Antigravity 模型说明](https://antigravity.google/docs/models/#orchestrator) · [Google 价目表](https://aistudio.google.com/docs/pricing) · [Claude 价目表](https://platform.claude.com/docs/en/about-claude/pricing)

### Qwen Code 成本公式

```
cost = non_cached_input/1M × price_in
     + cached/1M × price_cache_read
     + (output + thoughts)/1M × price_out
```

采集后 `input` 已转换为非缓存输入,成本重算时直接按拆分后的输入、缓存和思考字段计算。

### Hermes 成本

优先使用数据库中的 `actual_cost_usd`,回退到 `estimated_cost_usd`；两者都为 0 时按统一
价格表估算，避免 Hermes 自定义供应商未写入账单金额时把成本显示为 0。

### Pi Coding Agent CLI / OpenCode 成本

Pi 优先使用会话 JSONL 中的 `usage.cost.total`；OpenCode 优先读取 SQLite `message.data` 中的 `cost` 字段，旧版 JSON 文件同口径。若 Pi 成本字段缺失，或 OpenCode 成本为 0 且模型能匹配价格表，则按统一价格表用 input/output/cache_read/cache_write 回退估算。

Pi 经 Magpie 请求 `group/…` 时，Tokei 只在本机按路由组、响应 ID 摘要和会话 ID 核对
`~/.config/magpie/usage.jsonl` 中 `agent` 为 `pi` 的记录。会话头 `id` 对应网关的
`session` / `native_session`；同一响应优先采用同会话记录，没有会话标识时仅在唯一匹配时采纳，
冲突不会按最后一行覆盖。网关的 `served` 优先于 `model`，裸模型名按网关 `provider` 补前缀后
与既有模型写法归并；只有能落到价目表的模型才会被采纳，并按该实际模型的单价估算费用，
不使用 Pi 原本按路由组名记下的成本。首次查找最多读取最近 16 MiB，日志追加时只读增量和
少量重叠记录。缺响应 ID、缺记录、会话不匹配、冲突或模型未识别时仍保留 Token，显示
「路由模型未识别」，该部分不计入估算费用。日志轮转不会清除已经确认的历史归属。
Pi parser 7 会在旧缓存出现 `group/…` 时重新核对网关记录。

### Grok Build 成本

新版会话优先使用 `costUsdTicks`，每美元为 100 亿 ticks。缺失该字段时按已识别模型的 API
价格估算。订阅实际扣费以账单为准。

### Qoder / OpenClaw

仅汇总 Token，费用不参与聚合和排行。

### CodeBuddy Code 成本

CodeBuddy 的 `Credit` 是产品原生消耗单位，不等同于美元。Tokei 保留并展示 Credit；只有模型命中明确价格表时才计算美元估算，未知模型的美元成本保持为未知/零估算，不解释为免费。

---

## 5. 额度/配额

### Claude(套餐用量)

从 Claude Desktop 的 Chromium HTTP 缓存读取 `/usage` 响应(zstd 压缩):
- `q5` — 5 小时窗口已用百分比
- `q7` — 日窗口已用百分比
- `q5_reset` / `q7_reset` — 重置时间

### Codex(rate_limits)

从 rollout JSONL 中 `rate_limits` 字段读取:
- 根据 `window_minutes` 识别窗口,不依赖 primary / secondary 的固定含义
- `p5` — 5 小时窗口已用百分比(`window_minutes=300`)
- `pw` — 周窗口已用百分比(`window_minutes=10080`)
- `r5` / `rw` — 重置时间
- 5 小时、周和 Reserve 窗口到期后，保留上次读数和重置时间，标记为已重置，等新读数到达后再显示比例。本机没有新增 Token 也无法证明账号额度已回满。额度字段异常不影响有效 Token 记录。
- `plan_type` — 套餐类型
- `monthly_quota` — Codex 工作区月额度。读取[官方客户端使用的成员限额](https://github.com/openai/codex/blob/main/codex-rs/backend-client/src/client.rs)字段 `spend_control.individual_limit.remaining_percent`，或本地日志中的 `individual_limit.remaining_percent`。该数值直接代表剩余比例。明确标注 28 至 31 整天的窗口按已用比例换算。无限额、未知单位或缺少有效读数时不估算。月额度只在本机显示，不参与周预测和跨设备同步。

兼容 Codex 新旧返回结构:旧结构通常是 primary=5h、secondary=周;新结构可能只有 primary=周。

### Codex Luna Reserve(第二缸油)

OpenAI 给 Codex 的 fallback 额度:常规高级模型额度见底后,会话切到 `gpt-reserve`,
单独计量、单独重置,不占用主额度。日志特征:

- 用量:`turn_context`/`session_meta` 的 `payload.model` 为 `gpt-reserve`;
  同一文件可先走主额度后切 Reserve,因此事件级以 `token_count` 的
  `rate_limits` 为准(`limit_name=gpt-reserve` 或 `limit_id=base_model_inference`,
  主额度是 `limit_id=codex`)
- 额度:`limit_name=gpt-reserve` 的 `primary`(周窗口)的已用百分比与重置时间,
  与主额度独立展示
- 成本:Reserve 按 Luna 级别计价(`openai/gpt-5.6-luna` $0.20/$1.20),
  不吃 `gpt-5.5` 兜底;展示名为 `Luna Reserve` 而非裸 `GPT`
- 主用量/Daily/回顾/项目足迹均扣除 Reserve 部分,互不重叠

重置卡使用当前 Codex 登录态只读查询
`/backend-api/wham/rate-limit-reset-credits`。按仍有效且套餐支持的 `available` 记录计数。
有卡时缓存 1 小时，最早一张到期时提前复查。若 5 小时或周额度的重置时间比上次记录
后移超过 60 秒，下一轮采集就会提前查一次。5 分钟内的连续变化会合并。
窗口变化只触发查询，卡片数量由官方接口确认。
无卡时缓存 6 小时。网络失败且仍有卡时 5 分钟后重试，距上次成功超过 70 分钟则隐藏旧余额。
限流、未授权或接口不支持时退避 6 小时。同一账号的凭据更新仅在上次认证失败时触发立即重试。
查询固定发往 `https://chatgpt.com`，拒绝所有重定向。
本地保存数量、到期时间、额度重置时间与缓存校验信息，不保存卡片 ID、邀请信息或个人资料。

### Kimi Code(usages)

使用 Kimi Code CLI 已有的本机登录态只读查询 `https://api.kimi.com/coding/v1/usages`。
卡片以 100% 减去各窗口的已用百分比得到剩余额度。

- `usages.limit_5h`、`limit_7d` 和 `limit_month_total`（兼容 `limit_month`）按名称识别，
  分别读取 `used_ratio` 与重置时间。只有服务返回该窗口时才展示。
- `p5` / `r5` 保存 5 小时用量与重置时间。`pw` / `rw` 保持菜单栏的订阅窗口，
  月、周同时存在时保留月窗口，周窗口另存为 `p7` / `r7`。
- 兼容旧格式 `limits[]` 中折算为 300 分钟的窗口及顶层 `usage`。缺少 `used` 时可由
  `limit - remaining` 求得。没有窗口名称的订阅只显示“订阅额度剩余”，不推测周期。
- 套餐取自 `user.membership.level`。账户额度字段只用于本机，不随用量快照同步。

**凭据只读、绝不代刷。** access_token 由 CLI 写在
`${KIMI_CODE_HOME:-~/.kimi-code}/credentials/kimi-code.json`,有效期很短(实测约 30 分钟)。
Tokei 只读 `access_token`,从不使用同一文件中的 `refresh_token`:OAuth 刷新令牌通常带
rotation,由 Tokei 抢先刷新会顶掉 Kimi Code 自己的登录态。因此凭据过期时直接跳过这次
请求(发出去也必然 401),转为使用缓存并标记读数已过期。

窗口独立标记过期状态（`p5_stale`、`p7_stale`、`pw_stale`）。遇到下列情况会提示“额度读数已过期”并附读数时间。
- 窗口的 `resetTime` 已经过去 —— 这份读数不再代表当前窗口
- 读数本身超过 30 分钟未更新 —— 通常是 CLI 长时间未使用,登录态已过期

本机 Token 日志无法反推订阅剩余额度。过期窗口在取得新读数前不会自动显示为满额。

成功查询缓存 5 分钟;网络失败后 5 分钟内不再重试,避免每轮 30 秒刷新都白等超时。
可用 `TOKEI_KIMI_LIVE_QUOTA=0` 完全关闭该查询,关闭后 token 用量统计不受影响。

### Kiro 月度 Credits

仅开启 Kiro 卡片后，面板刷新才会要求本机 Kiro CLI 查询额度。先检查 `whoami` 的退出状态，
丢弃账号输出。查询在临时目录中运行，指定无工具、无 MCP、不继承默认资源的独立配置和
[`--v2`](https://kiro.dev/docs/reference/cli-commands/)。
部分 V3 版本会将 `/usage` 当作普通消息，因此查询失败不会回退到默认对话模式。

- 月度已用和上限取自 `Credits (U of L covered in plan)`。月剩余为 `max(0, L − U)`，
  上限大于 0 时计算已用比例 `100 × U / L`。百分比配对取整到小数点后一位，进度条按未取整的剩余比例绘制。
- 赠送余额按各笔赠送额度减去已用量后单列，不参与套餐比例。当前会话消耗、额外付费和 Token 都不叠加。
- 重置日期仅按 CLI 返回的日历日期展示，不推断时刻和时区。仅有计划名称、缺少数字或明细互相矛盾时不填零。
- 本地缓存最多 10 分钟，跨日期重新检查。同步、年度回顾及仅本机日志扫描不触发此查询。

### Grok Build 账号（原 Cursor）

[官方账单说明](https://docs.grok.com/x-subscription/usage-limits)将统一版桌面端和终端的用量都归在 `Cursor` 下。账号用量可能包含本机 CLI，无法据此拆出纯桌面端的消耗。账号卡默认关闭，沿用原开关和登录路径。

- [统一订阅与旧套餐](https://docs.grok.com/build/agents-window/help/models-and-usage/usage-limits)的计量方式不同。仅当同一桌面登录返回 `isUnified=true` 时，使用共享周额度和重置时间。剩余比例为 `100% − usagePercent`。缺少有效读数时不推算剩余值。
- 原套餐按接口返回的 Grok / Composer、第三方模型分池或请求次数显示。两个池的基数不同，不对百分比取平均。
- 账号 Token 为输入、输出、缓存读和缓存写之和。明确标为 `clientType=sand` 的事件归 Grok Bot。有 `usageEventId` 时按该 ID 去重。只有数值相同的记录仍分别计数。
- 账号明细从本年 1 月 1 日开始查询。分页失败时仅沿用同一登录最近一小时内的完整读数。账号用量在看板、分享汇总和年度小票中单列。

### Grok Build CLI

默认**只读本地日志**，不访问网络：

- 来源：`${GROK_HOME:-~/.grok}/logs/unified.jsonl` 中
  `billing: fetched credits config`
- `pct` — 当前周期已用百分比（`creditUsagePercent`）
- `reset` — 周期结束/重置时间
- `plan` — 套餐名（日志里的 `subscriptionTier`，如 SuperGrok）
- `window` — `week` / `month`（由 `currentPeriod.type` 推断）
- `source` 取 `log`、`cli`、`live` 或 `cache`

可选实时接口（**默认关闭**，需用户显式开启）：

- 配置：`~/.tokei/config.json` 中 `grok_live_quota_enabled: true`
- 或环境变量：`TOKEI_GROK_LIVE_QUOTA=1`（`0` 强制关闭）
- 优先执行官方 Grok CLI 的 `grok usage --json`，由 CLI 选择已有登录。单次最多等待 15 秒，查询和失败重试间隔为 5 分钟，换登录或上个窗口结束后重新确认。
- CLI 暂时查不到额度时，旧账单接口的凭据过期或返回 401 都不能证明 CLI 登录已过期。
- 旧版 CLI 可继续通过既有的 Grok 账单接口查询。该接口使用 xAI OAuth 登录，能返回 `products[]` 中各产品的占用比例。
- 查询失败时使用本地日志或短缓存。到达重置时间后显示「已重置」，保留实际历史百分比。

### Grok Bot

本地活动采集不访问网络。官方用量查询默认关闭；开启并明确授权后，Tokei 优先通过
macOS Keychain 读取 Grok Bot 的 Electron Safe Storage 密钥，在内存中解密当前账号的
短期 access token，再请求固定的官方 Sand usage status 与 usage-events 地址。用量请求固定
`clientType=sand`，只统计 Grok Bot 产生的 Token、缓存、模型和成本，避免混入同账号的 Grok Build
调用。账号标识、邮箱、会话内容和登录 Token 都不会写入 Tokei 输出。常规刷新使用禁止弹窗的
Keychain 查询，授权失效时静默降级。成功结果缓存 5 分钟，失败时最多沿用 1 小时缓存。首次授权
会由新进程再次验证长期权限，只有系统弹窗选择“始终允许”后才显示授权成功。macOS 和 Windows 未授权时
不会借用 Grok Build 桌面端登录态，本地会话活动仍可显示。

开启多设备同步时，官方 Token、模型、费用和额度汇总随快照同步。优先使用带当前额度的快照，
同等条件下选更新时间最新的一份。本地会话活动按设备累加。
额度过期不会删除已采集的用量。Token、模型和费用按日期持久化。只有本次查询的总数与收到的有效事件数一致，才覆盖查询范围内的完整日期；明细有缺口时只补入已收到的事件，保留历史。额度和明细的状态分别显示，`usage_fetch` 记录本次查询状态、事件数量及已保存明细的最新日期。
额度接口暂时失败而明细成功时，保留同一授权的最近额度和原读取时间。
接口报告的总条数可能包含无法计量的记录。卡片上的「部分返回」反映本次明细查询的状态，
不能用总条数与可用条数的差值推算漏掉的 Token。一次响应可能对应多笔账单，
「计量记录」只统计用量大于零的记录。本地消息和响应次数单独计算。

优先按事件 ID 去重。旧助手有时会为同一事件生成不同的摘要。合并两批不完整的明细时，
只有两条记录都没有明确的事件 ID，且毫秒时间、模型、四项 Token 和费用一致，
才按一对一匹配。保留单批内具有不同标识的多条记录。

#### 用官方账单核对 Grok Bot 用量

在 [Grok Dashboard](https://grok.com/dashboard/usage) 导出当前账号的 Grok Bot 用量明细 CSV。
选择明细表的导出，按周汇总的图表文件仅适合核对总量。已有授权时可在项目根目录离线导入，
无需重新授权。下面的命令从本地日期 2026-11-01 起合并两份账单，第二份文件可以省略。

```sh
TOKEI_GROK_BOT_QUOTA=1 python3 usage.30s.py --import-grok-bot-usage november.csv 2026-11-01 december.csv
```

- 只处理指定文件内产品为 `grok-bot`、类别为 `usage` 的记录。首次导入请确认导出账号与当前授权账号一致。
  同一批导入中有多个账号、同一账单 ID 内容冲突或后续导入账号不一致时，保留原账本并停止导入。
- 同批文件按账单 ID 去重。先按当地日期和 UTC 日期分别汇总，再合并本地跨日部分。
  重复导入同一个 UTC 日期的同一部分时取较完整的一份。请导出包含完整日期的明细。
- 每天分别比较接口和账单的 Token 合计，保留较高值，相同时优先采用接口数据。
  总量相同但模型归类不同的日期保留接口的模型和费用明细。仅在旧存档有两整段相同记录、
  账单能逐笔匹配其中多条记录且覆盖去重后的各项用量时，
  允许用账单更正虚高总量。原始存档保留，后续新读数会重新参与比较。
- 只在本机保存分日和模型汇总、最后计量时间、账号校验摘要及必要的去重信息。原始 CSV、
  邮箱和账单 ID 不会复制到同步快照。订阅内用量未列明费用时仅展示用量。
  卡片的「最新账单」指采用的账单中最后一笔有 Token 的记录时间。额度刷新不会自动下载新账单。

### 千问办公（QwenWork）

千问办公与 Qwen Code 是两个独立产品。本功能只读取额度，不参与 Qwen Code 的 token、成本或模型统计。

查询默认**关闭**，可通过设置开启，也可使用环境变量：

- `~/.tokei/config.json` 中 `qwenwork_quota_enabled: true`
- `TOKEI_QWENWORK_QUOTA=1` 开启；`TOKEI_QWENWORK_QUOTA=0` 强制关闭

开启后，Tokei 读取 `~/.qwenworkcn/mcp-adaptor.config`，并向其中限定为
`http://127.0.0.1:<port>` 的地址发送 JSON-RPC `POST`：工具固定为 `qw_query`，参数固定为
`{"key":"qwenwork.usage"}`。千问办公必须正在运行且已登录；本机 MCP 会由千问办公自行请求
官方额度。Tokei 不读取或解密 `auth-v2.dat`，不读取浏览器 Cookie，也不自动启动客户端。
为防止退出或切换账号后显示旧额度，Tokei 仅把 `.status.json` 的文件 generation 元数据纳入
缓存标识，不读取其中的姓名、邮箱等账号资料；接口明确返回不可用时会删除旧额度缓存。

额度口径：

- `segments` 是套餐积分和加购积分的 canonical 明细；`planCredits`、`addOnCredits` alias
  仅用于个人积分兼容，不能与 `segments` 重复相加；`sharedAddOnCredits` 只作为共享资源包 fallback
- `aggregateRemainingPercent` 表示**剩余百分比**，允许为 `null`；缺失时展示绝对积分，不反推已用百分比
- `total=0` 且 `remaining>0` 是合法的未知总额状态，例如 `total=0, remaining=2100` 应显示
  `2,100` 剩余积分
- `sharedResourcePackage` 单独展示，不并入个人套餐/加购积分余额
- 结果使用短缓存降低查询频率；实时查询失败时可显示标记为缓存来源的最近结果

千问办公首版只有绝对积分时不加入以百分比为口径的菜单栏额度源，额度在独立卡片展示。

### Qoder(credit)

从 QoderWork 日志 `main.log` 中提取 `userQuota`:
- `totalCredits` / `usedCredits` / `isQuotaExceeded`

---

## 6. 时间区间

所有工具按相同的 6 个区间聚合:

| 区间 | 含义 |
|------|------|
| `today` | 今天(本地时区) |
| `yesterday` | 昨天 |
| `week` | 本周(周一起) |
| `last_week` | 上周 |
| `month` | 本月 |
| `year` | 本年 |

同一条记录可能同时属于多个区间(如今天的数据同时计入 today / week / month / year)。

Claude、Codex（含 Reserve）和 Gemini 采用入账时的本地日期和小时。设备切换时区后，
采集器以上次保存到账本的扫描时间为分界。重新读取分界前的请求时沿用原时区，
之后的请求按新时区入账。这样，同一笔用量不会因为换了时区就多算一天。
有时区数据库时按请求当时的夏令时规则换算，否则沿用记录的 UTC 偏移。
额度周期仍按绝对时间选取请求。时区变更记录仅保存在本机，不随设备快照同步。

旧账本首次采用当前时区。对于升级前已经跨日重复的记录，采集器不会仅凭相邻日期
或相同的 token 数量自动删除历史用量。修复这类记录需要对照原始日志和历史快照。

---

## 7. 总 Token 数

菜单栏显示的"总 token"是当前会话(最近修改的 JSONL 文件)的全部 token 总和:

```
session_total = input + output + cache_read + cache_write
```

卡片内各区间的总 token 同理,按区间累加各字段后求和。

### Codex 续跑日志分段

同一 thread ID 可对应多个运行时日志分段，不能按记录数只选最大的文件。对含 response ID 的分段保留未覆盖响应，再在同任务分段间按 response ID 去重；冷扫描、增量追加和归档副本使用一致口径。旧日志无响应身份时保留既有副本选择策略。采集器 revision 5 / Codex parser 5 触发旧缓存重建。

### 续跑与历史账本边界修复

- 删除日志根目录或数据库后，各时间范围继续汇总本机账本里已保存的日期。恢复同一份日志后不重复累加。历史汇总无法还原未保存的会话、模型或速率，需用户主动开启的来源（如 Qoder IDE）关闭后仍不读取其历史。

- Codex 分段覆盖关系变化（包括多个分段变为单个完整分段）时重建去重结果；旧格式通知先于响应记录时，已计入的事件补齐 response ID。增量扫描与重新扫描使用相同的响应身份。
- DeepSeek Harness 从无来源明细的旧账本迁移时，已完整重建 token 的零余额不再保留旧币种费用；仍有无法重建的历史 token 时保留旧费用，不猜测历史汇率或渠道。
- OpenCode 仅有按日汇总的历史账本且日志不完整时，保留原日快照，避免新计价版本覆盖更大的历史总量。此时费用保持旧口径，直到现存日志恢复完整；无法据此精确分离被删除记录和后续新增调用。
- 项目排行显示人民币费用；活动热图颜色按每日 token 量计算，费用标签仍按美元、人民币分别显示，币种之间不相加。

### 额度轨迹的当前读数

- 当前周期用匹配重置时刻和窗口的额度读数，优先取本机，其次取同步设备的最新匹配读数。读数缺失时显示已记录用量。
- 历史周期按已观测的峰值展示。按分钟补齐峰值时，从该窗口首次被观测到之后取样，防止重锚前的读数进入新窗口。
- 「用满额度约」按已记录 Token 或 API 成本除以已用额度比例计算，估算随模型组合和设备覆盖变化。

### Antigravity 额度周期和容量估算

- 当前周优先匹配 Antigravity 返回的重置时刻。同一个有消耗的窗口在一次短暂的零用量读数前后都被观测到时，历史统计仍把这段用量计入同一周。
- 周额度提前回满时，官方下次重置时间可能不变。剩余额度上升至少 10 个百分点且达到 98% 时，等待下一次独立读数确认。相邻读数相隔超过 15 分钟时，只有同一可识别账号、同一周额度池先后两次读到 100%，第三次仍有至少 95%，才确认提前回满。三次确认读数各隔至少一个 5 分钟缓存周期，按分钟记录计算的间隔不超过 15 分钟。
- 提前回满的实际时刻可能落在采集空档内。轨迹以首次观测到回满的时间为近似分界，之前的用量留在上一段，新一段单独估算容量，官方下次重置时间保持不变。升级时只对当前周尚未分段的部分回看一次本机历史，不跨账号补算。
- 临时刷新失败时，同一窗口最近一小时的缓存可以带「上次读到」时间展示额度条。有效的新读数到达后恢复容量估算。
- 周期统计、预测和额度轨迹与现有周额度口径保持一致，仅记录 Gemini、Claude/GPT 的周额度；官方单列 Argon 周额度时，Argon 用量从共享 Gemini 池中分离。
- 每台设备的周期 Token 与 API 成本只统计该设备上 Antigravity conversation DB 的生成事件，排除 Gemini CLI JSON/JSONL。优先使用 `ModelUsageStats` 中的消息或响应标识（字段 7、11、12）摘要对生成、压缩、重试和分叉会话去重。缺失标识时按会话与事件位置去重，以秒级时间戳精确截取 `[周期开始, min(周期结束, 当前秒 + 1))`。
- 输入计数已含缓存读取，Token 总数为 `input + output + thoughts`，缓存不再重复相加。费用沿用各事件模型的当前价格。
- `antigravity_quota_usage.json` 仅保留事件身份哈希、时间、模型与 Token 元数据，独立于合并 Gemini 账本，避免重复计入全局统计；源数据清理后仍可重算最近约一年的周期，价格更新也可重新计价。合并 Gemini 账本中 Antigravity DB 也使用同一份去重后的事件快照，避免分叉会话重复复制父库历史时被多次累加。
- 升级时按旧会话和事件标识核对仍可读取的原始记录，只有能对应到同一响应 ID 的记录才会合并。已清理的会话缺少响应 ID 时，即使同一秒内的模型和 Token 数相同也保留，原库恢复后再核对。历史汇总已无来源明细的日期不会强制调低。
- 在参与同步的设备分别开启「合并 Antigravity 周用量」（配置项 `sync_antigravity_weekly`，默认关闭），完成同步后，Mac 的「全部」可按同一账号、额度池和周起止时间合并当前及历史周期。「本机」始终保留本机原始数。两台设备分别记录 2 亿、6 亿 Token 且无重复，最新账号已用 20% 时，合计 8 亿，估算用满约 40 亿。
- 仅在明确同步时写入按账号、池、周期派生的匹配和去重标识、每笔 Token 和估算费用、周额度读数及读数时间。不同周标识不同。请使用私有仓库，标识不能保证匿名。关闭后下一次同步移除该设备快照中的扩展字段，Git 旧提交不变。
- 重复响应由设备名排序后第一台计入合计。快照中的额度百分比取最新有效读数，历史周取最高已用百分比。跨账号、重置边界不同、疑似提前回满或同一响应的 Token 和费用不一致时不强行合并。已匹配多台但还有设备缺失时标明部分覆盖并暂停合并预测。超过 125 分钟的快照不参与当前周汇总。每台最多同步 5 万笔，超出预算的周期整体跳过。
- 「额度用满时本机约」按 `本机已记录 Token / 账号已用额度百分比 × 100` 折算，API 成本同理。假设本机在当期的消耗占比和模型组合保持稳定。跨设备无法核验同一账号时，即使选择「全部」也仅预测本机的贡献，其他设备的消耗不计入这项预测。
- Antigravity 有非零有效额度读数和已记录用量就直接估算，不设 3% 起算门槛；读数过期、用量为零或结果超出数值范围时不显示估算。无法归属的非零用量仅使已记录用量标注为近似，不关闭整个额度池的预测；零 Token 记录不影响完整性。不同周额度池的百分比互不合并。

### 菜单栏与托盘 Token 用量

- 显示内容可选额度百分比或 Token，用量来源独立保存，默认 Claude、Codex；已有额度设置保持原值。今日与卡片使用同一设备范围和计数规则，Codex 包含单列的重置卡用量，`reason` 已包含在输出中，不再相加。
- 本周期沿用额度轨迹的当前周期，以实际重置时间匹配（容差 120 秒），不能用自然周汇总代替。Claude、Codex 使用周周期，Grok 使用账号的周/月周期。本机模式只取周期设备明细中的本机部分，全部设备模式取周期合计；未知设备归属不冒充本机用量。
- Gemini / Antigravity 的今日用量沿用合并卡片；本周期只合计所选范围内 Antigravity 各个当前周额度池，不含 5 小时窗口及 Gemini CLI。缺少任何已知周额度池的周期记录时显示「—」，不把部分合计作为完整用量。
- 缺失、过期或不匹配的周期显示「—」，已确认的零用量显示 `0`，近似周期保留 `≈` 标记。Mac 双用量按来源顺序取前两项，单用量取最大的工具，悬停显示精确数值；Windows 在托盘悬停提示中显示，过长时使用紧凑数值以适应系统长度限制。

## 8. 年度小票（Wrapped）

年度小票读取本机账本和已同步到本机的快照，生成过程不联网。采集器用 `--dashboard --period <年份>` 输出一个自然年（本地公历 1 月 1 日至 12 月 31 日）的数据。先按工具、按天与持久账本取高水位，再汇总。年份周期额外输出以下字段，旧版本缺少相关记录时会省略对应的发现。

| 字段 | 含义 |
|---|---|
| `tool_months` | 每个工具 12 个月的 token，与 `tool_tokens` 同一口径，各月相加等于全年 |
| `story.today` | 生成数据时的本地日期，用来判断「本月至今」和同期对比的截止日 |
| `story.previous_year` | 上一年的全年 token 与活跃天数，以及截至去年同月同日的 token 与活跃天数（2 月 29 日对应去年 2 月 28 日） |
| `wrapped_years` | 有用量的年份，供年份选择器使用（所有周期都输出） |

### 发现的规则

同一份数据、同一组设置，印出来的小票永远相同。

- **最猛的一天 / 平日**：单日 token 峰值 ÷ 有用量日子的中位数。天数为偶数时取中间两个值的平均数，保留小数再计算倍数。有用量的日子不足 14 天，或中位数为 0 时不计算。峰值并列取较早的一天。
- **最忙的月份**：token 最多的月份及其占全年的比例，并列取较早的月份；该月尚未结束时标注「本月至今」。
- **编程人格**：每个候选都有阈值，超过阈值最多的胜出，并列按下列顺序，都不达标则为「稳健派」。夜猫子：22:00–04:59 的 token ≥ 30%；早起鸟：05:00–08:59 ≥ 12%；周末战士：周末 ≥ 30%；模型探索家：用过 ≥ 8 个模型；工具死忠：单一工具 ≥ 80%（且工具明细覆盖全年）；马拉松选手：最长连续 ≥ 30 天。只有全部 token 都有小时记录时才评选夜猫子和早起鸟。缺少部分小时记录时，图表注明覆盖率。代理可以自动运行，使用时段不代表个人工作时长或作息。
- **领先工具更替**：按 `tool_months` 找每个月 token 最多的工具。一个月的 token 不到全年的 2%，或第一名并列时，该月不计。只有相邻两个自然月都有明确的领先者且不同，才算一次更替，小票显示最近的一次；至少两个月连续、有效且都是同一个工具领先时显示「连续领跑」。不会跨过空月、并列月份或用量太少的月份推断连续领跑。
- **输出与缓存复用**：优先使用与年度总量核对过的工具汇总，缺少汇总时按可验证的模型明细计算。推理只算一次（Codex、OpenClaw、Muse Code 的推理已含在输出里）；缓存复用是缓存读取占已知明细 token 的比例。明细不足全年时，明细页标注覆盖率，封面、总结和分享文案不采用缺少完整明细的输出或缓存比例。GitHub Copilot 只有输出，小票页脚保留「仅输出」。
- **项目专注度**：前两个项目的 token ÷ 全部归属到项目的 token（分母包含未列出的长尾项目）。只有一个项目时显示「全在一个项目里」，没有项目归属时整张省略。旧数据缺少项目总量、又无法确认名单完整时，只展示可查到的数量，不计算比例。
- **与去年对比**：已结束的年份与上一年全年比较；进行中的年份与去年同期（截至去年同月同日）比较。上一年没有可用的 token 或活跃天数基数时不作比较。若上一年的记录从 2 月或更晚开始，月份页注明起始日期并省略增减幅度。1 月已有记录也不能保证历史从未中断。
- **封面总量**取所选年份的年度汇总。走势从 1 月 1 日起每 7 天一组，年末不足 7 天单独一组，最高一组标成橙色。多设备逐日用量少于年度总量时，Mac 保留已知走势并注明覆盖率。逐日用量超过总量时省略小票走势图。
- **封面亮点**按顺序取第一项符合条件的数据。有同比变化 ≥ 25% 时优先显示，其次为最猛的一天 ≥ 平日 3 倍、最忙的月份占全年 ≥ 25%（至少 3 个月有用量）、缓存复用 ≥ 60%、前两个项目占比 ≥ 75%（至少 2 个项目）。无符合项时保留总量。

### 金额

年度 API 估价只显示第 5 节的 `cost`（美元）。`cost_cny` 用于识别混合币种，保留在原始统计中，不折算、不计入美元小计。订阅实付以账单为准。

- 本机数据面板和年度小票按工具、按日期核对扫描结果和历史账本。每种工具每天的 Token 只取一次，保留较完整的记录，再加总到对应周期。这样即使同一天某个工具清理了日志，另一个工具新增了用量，两部分也都能保留。
- 首页提示条复用已加载的同年用量。12 月至次年 1 月 7 日，本机采集器从内存账本汇总年度费用。使用模型单价估算的工具，其逐日明细与记录的 Token 和费用能核对上时，按工具卡相同的规则估价。明细不完整时保留原金额。按请求计价的记录沿用采集值，历史账本保持不变。美元在所选周期合计后按美分四舍五入。金额大于零且不足半美分时保留原值，显示为 `<US$0.01`。这份预览仅随本机刷新返回，不写入跨设备快照，也不单独请求价格。Mac 的「全部」按面板合并后的设备汇总计算。Grok 仅纳入有真实用量的本机推理，独立的 Grok Build 账号和 Grok Bot 均不叠加。1 月展示上一年时，Mac 会查找已缓存的历史日期和年份匹配的设备快照。同一设备优先使用完整年度快照。无对应年份的费用时显示普通提示，不额外启动采集。
- 第一张年度小票取打开时的年度汇总。首页与小票只列美元估价。用显示的美元金额除以 4 并四舍五入，换算为咖啡杯数，低于 4 美元显示「不到 1 杯咖啡」。只有人民币费用时，首页保留原提示，小票省略估价和杯数。
- 「分享时隐藏费用」默认开启。标有「仅自己可见」的金额与换算仅在本机预览中出现。默认生成的单图、长图和文案排除金额、费用排名、咖啡换算和费用类徽章。此时徽章数按 12 类计，总结小票中选中的费用项换成其他数据。
- 主动在分享图中显示费用时，仍只列美元，格式为 `US$1,234.56`。混合币种的美元合计标为「API 估算小计（部分）」，省略咖啡换算、费用排名、费用徽章和基于费用的调侃。模型 token 或费用明细与全年合计不符时，也不显示费用排名。仅有人民币费用时，费用详情标明「暂无美元数据」。

### 已知限制

- Mac 的海报、小票和分享图共用一次年度读取。「全部」模式的当年总量、工具用量和费用沿用数据面板的年度汇总。逐日记录按本地日期合并，同一天只算一个活跃日。缺少某台设备的逐日记录时，仍计入它的年度汇总，不把差额分摊给任何日期。往年优先用日期范围匹配的年度快照，否则只加入该年有记录的日期，不能从当前年度推算往年。同步未提供完整的往年基数或逐月工具拆分时，省略跨设备同比和工具更替。
- 合并时逐台设备、逐个工具核对模型明细。旧设备的 Claude 模型用量超过工具合计时，先核对该设备同一周期的账本。只有输入、输出、缓存读写和费用都能核对、模型名能唯一匹配的日期才恢复模型归属。缺失或冲突的部分列为「未归属模型」，保留在工具和年度总量中。Codex 只有汇总的旧记录不推断具体 GPT 型号。模型费用超过工具费用，或 Token 完全匹配但费用对不上时，面板用「—」代替可疑金额，年度回顾省略费用排名。
- 旧快照缺少「全部」时，先读取该设备原有的年度数据作为兼容值，再进行跨设备合并，避免重复加入已合并的年度数据。项目名单不全时仅显示已知项目小计和项目数下限。
- macOS、Windows 和 Linux 的年度小票通过 `--separate-cursor` 单列已缓存的 Grok Build 账号用量。该用量不计入设备总量，不归入具体项目，也不写入各设备的工具账本或同步快照。
- 人民币费用没有换算为美元，所以含人民币记录的年份只能给出美元小计。
- 年份选择器列出持久账本和现存日志中有正数 token 的年份，并保留默认年份。1 月默认打开上一年。
