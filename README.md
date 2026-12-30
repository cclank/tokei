<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS_13+-black?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+">
  <img src="https://img.shields.io/badge/platform-Windows_x64-0078D6?style=flat-square" alt="Windows x64">
  <img src="https://img.shields.io/badge/swift-5.9+-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.9+">
  <img src="https://img.shields.io/badge/python-3.8+-3776AB?style=flat-square&logo=python&logoColor=white" alt="Python 3.8+">
  <img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="MIT License">
  <a href="https://github.com/cclank/tokei/stargazers"><img src="https://img.shields.io/github/stars/cclank/tokei?style=flat-square&color=yellow" alt="Stars"></a>
  <a href="https://github.com/cclank/tokei/releases"><img src="https://img.shields.io/github/v/release/cclank/tokei?style=flat-square&color=blue" alt="Release"></a>
</p>

<h1 align="center">⏱ Tokei 知度</h1>

<p align="center">
  <strong>macOS / Windows AI 编程用量监控</strong><br>
  <sub>了然于心，掌控全局。</sub><br><br>
  <a href="https://tokei.lanshuagent.com">🌐 官网</a> · <a href="https://github.com/cclank/tokei/releases/latest">⬇️ 下载</a> · <a href="#contributors">贡献者墙</a> · <a href="#english">English</a>
</p>

---

## 什么是 Tokei？

Tokei 是一款 **macOS 菜单栏应用**，实时追踪 20+ 款 AI 编程工具的用量、成本和额度。Token 统计以本地日志为主，额度查询使用对应工具已有的本机登录态或用户明确保存的 API Key。

**Windows 版**提供主窗口和托盘快捷面板，安装包内置 Python。两种平台的安装包均可从 [GitHub Releases](https://github.com/cclank/tokei/releases/latest) 下载；Windows 的使用与构建说明见 [windows/README.md](windows/README.md)。

### 支持的工具

| 工具 | 追踪指标 |
|------|----------|
| **Claude Code** | Token（输入/输出/缓存）、成本、配额、模型 |
| **Codex CLI** | Token、成本、配额、会话 |
| **Skydive**（macOS） | 本机会话时长、任务数、Codex 共享周额度和按时长估算的消耗 |
| **Gemini / Antigravity CLI** | Token、思考量、成本、模型 |
| **Grok Build 账号（原 Cursor）** | 账号 Token、请求、API 价成本和模型明细。统一订阅显示共享周额度，旧版按原套餐显示 |
| **Zed** | Edit Predictions、订阅周期、账号与套餐 |
| **Kiro** | 月度 Credits 已用量、剩余量、用量占比和重置日期，赠送余额单列。默认关闭 |
| **Sub2API** | 日/周/月额度、限流窗口、余额、请求与 Token 摘要 |
| **z.ai / GLM** | 近 30 天账号 Token、按模型统计、会话/周期/MCP 额度、BigModel CN 余额 |
| **Grok Build CLI** | 本机 Token（输入/输出/缓存/推理）、会话、上下文、延迟和额度，可选实时查询 |
| **Grok Bot** | 本地会话活动；授权后显示官方 Token、缓存、模型、成本与账号额度 |
| **豆包工作（Doubao Work）** | 已缓存的 Agent 新建会话数、历史保留；连接豆包账号后可查询当前时段和 7 天额度、重置时间；尚无精确 Token 和速率 |
| **Qoder Desktop** | Token、缓存、会话、调用次数、模型、[可选的组织成员 IDE 实扣积分](docs/qoder-ide-credits.md) |
| **QoderWork** | Token、调用次数、子 Agent、时长、上下文 |
| **Qoder CLI** | 会话、调用、工具、活跃时长、估算 Token |
| **Qoder CN** | 国内版单独统计：会话、调用、活跃时长、Credits；有精确 usage 时显示 Token |
| **Hermes** | Token、成本、缓存命中率、模型 |
| **ZCode** | Token（输入/输出/缓存/推理）、成本、模型 |
| **MiMoCode** | Token（输入/输出/缓存/推理）、成本、模型 |
| **DevEco Code** | Token（输入/输出/缓存/推理）、模型、会话、项目；内置华为通道免费，只展示消息里记录的成本 |
| **OpenClaw** | Token、成本、任务、模型 |
| **Pi Coding Agent CLI** | Token、成本、缓存命中率、模型、项目 |
| **Prime Agent** | Token、成本、缓存命中率、模型、项目（含 RLM 子代理） |
| **WorkBuddy** | Token、成本、缓存命中率、模型、项目 |
| **WorkBuddy Intl.** | Token、成本、缓存命中率、模型、项目 |
| **CodeBuddy Code** | Token、缓存命中率、原生 Credit、模型、项目；不读取账户余额 |
| **DeepSeek Harness** | Token（输入/输出/缓存/推理）、成本、模型、项目 |
| **OpenCode** | Token、成本、缓存命中率、模型 |
| **Qwen Code** | Token、思考量、成本、模型 |
| **千问办公（QwenWork）** | 套餐与加购积分余额、团队共享资源包 |
| **Qoder** | Token、调用次数、配额 |
| **QoderWork** | Token、调用次数、配额 |
| **Kimi Code** | CLI 和 Kimi 桌面端内置 Kimi Code 的 Token（输入/输出/缓存）、会话、模型、项目，另可读取 CLI 订阅额度 |
| **Muse 桌面版**（macOS，默认关闭） | 主聊天的输入、输出、平均输出速度、首字延迟和本机历史统计 |
| **Muse Code** | Token（输入/输出/缓存/推理）、成本、模型、项目 |
| **Command Code** | Token（输入/输出/缓存）、成本、模型、项目 |
| **Reasonix** | 有明确输入与输出的本地用量、缓存、推理、调用次数、模型和 API 估价 |
| **TRAE Code CLI** | CLI 2.0 会话中记录的 Token、缓存、推理、会话、模型和 API 估价 |
| **GitHub Copilot** | 已核实输出（含推理，Output only）、Premium Requests、会话、模型、项目（本地日志） |
| **Devin** | Token（输入/输出/缓存）、成本、模型、会话；日/周/消息额度、套餐与账号、超额余额 |
| **MiniMax Code** | Token（输入/输出/缓存）、成本、模型、会话、项目；可选 Token Plan 5 小时 / 周额度（填入 Key 后联网查询） |

## 功能一览

### 实时监控
- 30 秒自动刷新，菜单栏直接显示配额/用量
- 菜单栏支持经典白、彩色、刻度、圆点、数字、星轨、椰影 7 种样式
- 双额度、单额度、仅图标 3 档信息量，最窄只占一个状态栏槽位
- 按工具展示卡片，一眼掌握所有 AI 工具状态

### 成本估算
- 基于 API 实际定价估算成本（非订阅费用）
- CodeBuddy 优先展示产品原生 Credit；没有精确价格的模型不会冒充美元成本
- 后台每天更新 OpenRouter 模型目录，并核对 OpenAI 官网 Standard 价格；发现缺价模型时提前检查，Mac / Windows 共用
- DeepSeek Harness 官方路由按请求时间使用工作日北京时间潮汐价格；OpenRouter 等其他路由仍按价格表计算
- 核对结果保留来源与时间；价格变化后重算缓存费用，不清除 Token 历史，失败时继续使用上次有效价格
- 本地价格覆盖（`pricing_overrides.json`），自定义值仍优先；安装时复制的内置默认值会跟随官方核价更新
- 未知模型沿用同档位上一版或已有兜底价，Codex 模型明细会标明估算参照；详见[自动价格核对](docs/automatic-pricing.md)

### 数据面板
- 每日成本折线图
- 每周热力图
- 工具用量占比分析

### 时间维度
- 今天 / 昨天 / 本周 / 上周 / 本月 / 今年
- macOS：点时间选项旁的日历，自选起止日期（含首尾两天），查看本机账本中的工具用量、成本、每日趋势和模型排行。
- 随时切换，对比不同时段用量趋势

### 项目追踪
- 按项目维度查看 Claude Code / Pi / WorkBuddy / WorkBuddy Intl. / CodeBuddy / Grok Build 用量
- 了解每个项目消耗了多少 Token 和成本

### 多设备同步
- 基于 Git 的跨设备同步（Mac + Linux 服务器）
- Mac 端设置里一键开启
- 远程 Linux 服务器支持 crontab 自动采集和同步
- 也可以让 Claude Code 帮你自动完成全部配置

### 年度回顾（Wrapped）
- 从数据面板的「年度回顾」选择年份。打开时会一边展示封面，一边读取本机数据。点击封面或按回车可跳过片头。系统开启「减少动态效果」时直接显示静态页面，手动播放。
- macOS 会在当前屏幕居中打开无框回顾。封面淡出后，小票和海报悬浮在桌面上。宽屏下，两侧的数字和光影会随翻页变化。点顶部的回转箭头可用同一份数据重播。
- 2026 年回顾的右侧会随翻页依次出现[八个年度热点](docs/annual-moments.md)。点月份可暂停回看，窄窗口点右箭头上方的圆形小图展开。切换热点不改变用量统计，导出图片只保留小票或海报。
- 第一张小票展示全年用量，播放到最后会揭晓年度总量、黑胶时钟、用量山峰三张海报。也可以随时点「年度海报」跳过小票，再点「年度小票」回到刚才那页。
- 小票、海报和导出图片共用同一份年度数据。macOS 沿用数据面板的「本机」或「全部」设备范围。Windows 和 Linux 统计本机工具。三端都单列 Grok Build 账号用量，避免与本机 CLI 重复相加。按日和按小时的明细不全时，海报标明覆盖率。
- 首页仅在本机时间 12 月 1 日至次年 1 月 7 日提醒。打开对应年份的回顾或关闭提示后，本设备本年度不再提醒。1 月默认回顾上一年，过期后仍可从数据面板查看。
- 首页提示条和第一张小票只显示按 API 单价估算的年度美元金额，并按每杯 4 美元换算成咖啡杯数。其他币种不折算，订阅实付以账单为准。首页复用已加载的数据，缺少对应年份的美元费用时保留原提示，小票省略估价行。
- 小票首页显示所选自然年的 Token 总量、精确数值和活跃天数。Mac 合并视图会标明每日明细覆盖率，无法核实模型的用量标为「未归属模型」，仍计入全年总量。同比变化、最忙的一天等亮点的选取规则见 [CALCULATION.md](CALCULATION.md#8-年度小票wrapped)。
- 点两侧箭头或按左右方向键可连续翻页，从第一张海报往回翻就回到总结小票。按空格键暂停，点缩略图或「跳到总结」可直接跳转。总结小票的主打数字、三项辅助数据和徽章可以自选，也可以恢复自动。
- 「隐藏项目名」和「分享时隐藏费用」每次进入、切换年份或重新打开面板时默认开启。标有「仅自己可见」的估价和咖啡数只在屏幕上显示，复制、保存、分享图片和自动生成的文案都不包含这行。眼睛按钮仅供私下查看，返回分享预览后才可复制或保存。总结选项按年份保存在本机，切换隐私设置或年份时清空编辑过的文案。
- 「复制单图」复制当前页。「复制长图」在小票页生成一张连续的小票，在海报页按顺序拼接三张海报。Mac 上分别可用 ⌘C 和 ⌘⇧C，海报导出会保留选中的月份、小时和日期。
- 「分享此页」和「分享长图」打开系统分享菜单，由你选择接收方。Windows 和 Linux 环境支持图片分享时会显示这两个按钮，也可以复制长图后粘贴。
- 在小票下方点「…」可保存图片、编辑文案或自定义总结。单张小票可保存为 9:16（1080 × 1920）或 4:5（1080 × 1350）的 PNG。每次保存整套都会在「下载」中新建文件夹。「文案」可生成并编辑一段分享文字，只复制到剪贴板，不会自动发布。
- macOS 回顾卡片和两端的年度小票均以美元显示费用（`US$1,234.56`），按 API 价格估算，不代表订阅实付。只有人民币记录的费用不换算、不相加：美元合计会标注为「部分」，全无美元记录时显示「暂无美元数据」。日志不完整时，小票会注明明细覆盖率。

### 界面语言（macOS 和 Windows）
- 在「设置 → 界面 → 语言」选择简体中文、繁體中文、繁體中文（香港）、English、Français、日本語、한국어，或跟随系统。
- 「繁體中文（香港）」采用香港书面语，界面、提醒、年度收据及分享文案统一使用「私隱」「帳戶」「網絡」「項目」等香港常用词。
- 首次使用会优先采用系统首选语言列表中的第一种中文。手动选择「跟随系统」后只看首选语言，不支持的语言默认显示英文。

### 久坐提醒
- 感知空闲状态，智能提醒休息
- 可自定义间隔时间

### 隐私优先
- 核心 Token、成本和项目统计均在本机完成，不向 Tokei 服务上传这些用量数据。Grok Build 账号与 z.ai 还可读取对应 Provider 返回的账号级 Token/模型摘要
- 应用活跃统计默认开启，可在「设置 → 隐私与额度 → 应用活跃统计」关闭；升级保留已明确关闭的选择，重新开启于下次启动生效。启用期间，每次应用启动仅尝试上报一次随机安装 ID、Tokei 版本、系统名称和主次版本；服务端记录首次/最近活跃时间及最近一次来源 IP。关闭后停止发送，已发送的数据不会自动删除。安装 ID 独立保存在本机，不进入多设备同步。详情见 [应用活跃统计说明](docs/activity-statistics.md)
- Codex 重置卡以官方返回的可用张数为准。有卡时检测到额度重置时间明显后移就提前复查，相邻变化会合并。平时有卡每 1 小时、无卡每 6 小时复查
- Codex 用量来自设备会话与已保存历史，账号累计可另行[按日期对账](CALCULATION.md#codex-账号对账)。默认离线，不会自动查询账号累计
- Kimi 桌面端只提供本机的会话用量。额度查询使用 Kimi Code CLI 已有的登录态，只读有效的 `access_token`，不代为刷新，也不读取桌面端密钥。可用 `TOKEI_KIMI_LIVE_QUOTA=0` 关闭
- Grok 实时额度默认关闭，可选择只读本地日志
- Grok Bot 本地活动读取会话快照，不按文本量估算 Token。官方用量查询默认关闭。授权后只查询 `sand` 客户端的官方 Token、模型、成本和额度，登录 Token 只在内存中使用。额度和用量明细独立更新。明细不全时可[用官方账单离线核对并补录](CALCULATION.md#用官方账单核对-grok-bot-用量)，无需重新授权
- Doubao Work 会话统计默认只读 IndexedDB。按 Agent 会话的创建时间统计“新建会话”，普通聊天不计入；仅覆盖客户端已缓存的会话。Tokei 缓存及账本仅保留哈希会话标识和时间信息，清理源缓存后已采集的统计仍保留；多设备同步按标识去重。可选的“豆包工作额度查询”默认关闭：主动连接并登录豆包官网后，Tokei 在自己的持久网站会话中每 5 分钟静默刷新当前账号额度，不导入其他应用的 Cookie 或登录凭据，失效时不自动打开登录窗口。额度只保存百分比和时间，不参与多设备相加；当前没有可核对的 Token、成本和生成耗时
- 千问办公额度默认关闭；开启后仅调用官方桌面端的 `127.0.0.1` MCP，由已运行并登录的千问办公查询官方额度
- Tokei 不读取或解密千问办公的 `auth-v2.dat`、浏览器 Cookie 或 `.status.json` 账号资料；仅用 `.status.json` 文件元数据使切换账号后的额度缓存失效，也不会自动启动千问办公
- Grok Build 账号、Zed、Sub2API、z.ai 卡片默认关闭，开启后才查询额度。Sub2API 与 z.ai API Key 保存于 macOS Keychain，不写入 `config.json` 或额度缓存
- MiniMax Code 的 Token 统计只读本机运行时库与日志，不联网；额度查询默认关闭，只有在「设置 → Provider 额度」填入 Token Plan Key 后才调用 MiniMax 官方 remains 接口（Key 存 macOS Keychain）。Tokei 不读取、不复用 MiniMax Code 的登录态
- Grok Build 账号卡沿用桌面端的本地登录状态和原 Cursor 开关。Zed 以禁止交互的方式读取现有 Keychain 登录态，不会弹出授权框
- Kiro 需先安装并登录 [Kiro CLI](https://kiro.dev/docs/getting-started/installation/)，在「设置 → 显示卡片」中开启。Tokei 每 10 分钟通过本机 CLI 查询 [`/usage`](https://kiro.dev/docs/reference/slash-commands/#usage)。CLI 自行使用登录状态访问 Kiro，Tokei 不读取登录密钥。只显示套餐 Credits，不计入 Token、成本或跨设备同步
- Grok Build 与 z.ai 的账号级统计在 Dashboard 中单独展示。Grok Bot 本地快照没有 Token 字段，因此官方模型用量直接并入“模型用量”，额度仅在 Grok Bot 主卡片展示
- 开启多设备同步后，Grok Bot 的官方 Token、模型、费用和额度汇总会进入同步快照；界面采用时间最新的一份账号数据，不会按设备重复相加
- Grok Bot 额度按实时状态过期；已采集的 Token、模型和费用按日期长期保留，后续成功查询只更新对应日期，不会因授权或网络暂时失效而清空
- Antigravity 额度只连接已运行客户端的 `127.0.0.1` language server，不会自动启动客户端；CSRF 凭据取自进程环境或 IDE 的 `daemon/ls_*.json`、`daemon/hub_*.json`，端口已失效的旧凭据会被丢弃；接口提供 Gemini 4 Argon 独立周额度时单独展示，与原有 Gemini 共享额度分开
- Provider 账号标签只保存在本机。Antigravity 周用量合并默认关闭。开启后，私有 Git 快照还会包含每周轮换的匹配与去重标识、每笔 Token 和预估费用、周额度读数和读数时间，不包含邮箱、凭据、逐笔时间或会话正文。
- 其他联网操作包括检查/下载更新，以及手动更新模型价格表
- CodeBuddy 只读取本地 `~/.codebuddy/projects` 会话 JSONL；不读取 auth、local storage、trace、日志或会话正文，也不会发起账户额度请求

## 快速开始

1. 从 [GitHub Releases](https://github.com/cclank/tokei/releases/latest) 下载最新 DMG
2. 打开 DMG，将 Tokei.app 拖入 Applications 文件夹
3. 首次打开如被 macOS 拦截，在终端运行：`sudo xattr -rd com.apple.quarantine /Applications/Tokei.app`
4. 打开 Tokei 即可

<details>
<summary>从源码构建</summary>

```bash
git clone https://github.com/cclank/tokei.git
cd tokei/Tokei
TOKEI_LOCAL_BUILD=1 bash package.sh
open Tokei.app
```

本地验证包在设置中显示“本地验证版”，不检查线上更新，避免尚未发布的改动被发布包覆盖。
正式发布由 `release.sh` 使用 `TOKEI_LOCAL_BUILD=0` 打包，保留正常的更新功能。

`package.sh` 会优先使用本机可用的 Developer ID / Apple Development
证书，让 Keychain 中的 Provider 密钥在重复构建后仍可访问；没有证书时会回退到
ad-hoc 签名。可用 `TOKEI_CODESIGN_IDENTITY=- bash package.sh` 强制 ad-hoc，或用
`TOKEI_CODESIGN_IDENTITY="证书名称" bash package.sh` 指定签名身份。
这套自动探测只作用于本地源码构建；官方发布的 DMG 一律是 ad-hoc 签名。

</details>

## 多设备同步配置

Tokei 支持通过私有 Git 仓库在多台机器间同步用量数据。

**Mac 端：** 打开设置 → 多设备同步 → 开启，选择一个 Git 仓库目录。

如需合并 Antigravity 周用量，在使用同一账号的设备上分别开启「合并 Antigravity 周用量」，同步后切到「全部」。本机视图仍显示本机记录。使用脚本同步的设备可在现有配置中加入 `"sync_antigravity_weekly": true`。请仅使用私有仓库。关闭并再次同步可移除最新快照中的匹配数据，旧提交仍会保留。[合并规则与范围](CALCULATION.md)

**远程 Linux 服务器：**

```bash
git clone <你的私有仓库> ~/.tokei/sync
curl -fsSL https://dl.lanshuagent.com/tokei/usage.30s.py -o ~/.tokei/usage.30s.py
echo '{"sync_dir":"~/.tokei/sync","device_id":"'$(hostname -s)'","auto_sync":true,"sync_interval":30}' > ~/.tokei/config.json
cat > ~/.tokei/tokei-sync.sh <<'SH'
#!/bin/bash
set -euo pipefail
exec 9>"$HOME/.tokei/sync.lock"
flock -n 9 || exit 0
cd "$HOME/.tokei/sync"
python3 "$HOME/.tokei/usage.30s.py" --json >/dev/null
device_file=$(find . -maxdepth 1 -type f -iname "$(hostname -s).json" -print -quit)
[ -n "$device_file" ] || device_file="./$(hostname -s).json"
for peer_file in ./*.json; do
  [ "$peer_file" = "$device_file" ] && continue
  git restore --staged --worktree -- "$peer_file" 2>/dev/null || true
done
git add -- "$device_file"
git diff --cached --quiet || git commit -qm "chore(sync): update $(hostname -s) usage"
for attempt in 1 2 3; do
  git fetch -q origin main
  if ! git rebase -q origin/main; then
    git rebase --abort 2>/dev/null || true
    exit 1
  fi
  git push -q origin HEAD:main && exit 0
  sleep "$attempt"
done
exit 1
SH
chmod +x ~/.tokei/tokei-sync.sh
# 每 30 分钟自动采集并同步，日志写入 ~/.tokei/sync.log
(crontab -l 2>/dev/null | grep -v 'tokei-sync.sh'; echo '*/30 * * * * ~/.tokei/tokei-sync.sh >> ~/.tokei/sync.log 2>&1') | crontab -
```

## 数据来源

核心 Token、成本和项目统计来自 **本地日志文件**。额度查询使用对应工具已有的本机登录态或 Keychain API Key；需联网的额度功能会在下表标明。

| 工具 | 日志路径 |
|------|----------|
| Claude Code | `~/.claude/projects/`，以及 [Claude Desktop 留存的 Code、Cowork 和聊天计数](CALCULATION.md#claude-desktop) |
| Codex CLI | `~/.codex/sessions/`、`~/.codex/archived_sessions/` 中的 `rollout-*.jsonl` 与 `.jsonl.zst` |
| Skydive | `~/Library/Application Support/com.openai.sky.dive/Tasks/*/primary.sqlite3`。按会话时间戳合并重叠时段，历史统计保存在 `~/.tokei/skydive_history.json`，不参与设备同步。独立消耗为估算值。 |
| Gemini / Antigravity CLI | `~/.gemini/antigravity-cli/conversations/*.db`、`~/.gemini/gemini-cli/conversations/*.json`、`${T3CODE_HOME:-~/.t3}/userdata/providers/antigravity/*/antigravity-acp/conversations/*.db`、Orca 应用数据目录下的 `agy-sessions/*/conversations/*.db` |
| Grok Build 账号（原 Cursor） | `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb` 登录态和官方用量、额度接口（卡片默认关闭） |
| Zed | `~/.config/zed/settings.json` + Zed Keychain 登录态 + Cloud API（卡片默认关闭） |
| Kiro | 本机 Kiro CLI 的 `whoami` 退出状态和 `/usage` 月度明细。需要支持 `--v2` 的 CLI 版本。仅 IDE 登录不保证 CLI 已登录 |
| Sub2API | macOS Keychain API Key + 自定义 Base URL 的 `/v1/usage`（卡片默认关闭） |
| z.ai / GLM | macOS Keychain API Key + Global/BigModel CN quota / model-usage API（卡片默认关闭） |
| Grok Build CLI | `${GROK_HOME:-~/.grok}/logs/unified.jsonl`（含真实 token + billing 额度）+ `sessions/*/*/{summary,signals}.json`；可选实时账单接口（设置里默认关闭） |
| Grok Bot | `~/Library/Application Support/Grok Bot/sand-client-persistence/*.{blob,kblob}`（本地活动），可选 Sand 官方明细与额度查询（默认关闭），支持离线导入 Grok Dashboard 账单 |
| Doubao Work | macOS：`~/Library/Application Support/DoubaoWork/Default/IndexedDB/chrome_doubaowork-{chat,launcher}_0.indexeddb.leveldb`；Windows：自动发现 `%APPDATA%/DoubaoWork`、`%LOCALAPPDATA%/DoubaoWork` 及其 `User Data` / `Default` / `Profile *` 目录；可用 `TOKEI_DOUBAOWORK_DIR` 指定数据根目录、profile 或单个 LevelDB 目录 |
| Hermes | `~/.hermes/state.db` + `~/.hermes/profiles/*/state.db` |
| OpenClaw | `~/.openclaw/state/openclaw.sqlite` 动态发现 agent SQLite；`transcript_events` 正文兼容 `event_json` 与 `event_zstd`（Python 3.14+ 标准库或已安装的 zstandard 解码）两种存储；兼容旧版 `agents/*/sessions/*.jsonl` |
| Pi Coding Agent CLI | `~/.pi/agent/sessions/<project>/*.jsonl` |
| Prime Agent | `~/.prime/agent/sessions/*.jsonl` + `session-artifacts/**/**/*.jsonl` |
| WorkBuddy | `~/.workbuddy/projects/<project>/*.jsonl` |
| WorkBuddy Intl. | `~/.workbuddy-ai/projects/<project>/*.jsonl` |
| CodeBuddy Code | `~/.codebuddy/projects/**/*.jsonl`（含 `subagents`） |
| DeepSeek Harness | `~/.dsh/sessions/**/session.jsonl.zstd`（优先 App 解压缓存；无缓存平台由采集器直接流式解压） |
| OpenCode | `~/.local/share/opencode/opencode.db`，旧版回退 `storage/message/` |
| Qwen Code | `~/.qwen/usage/token-usage-*.jsonl` + `~/.qwen/usage_record.jsonl` |
| 千问办公（QwenWork） | `~/.qwenworkcn/mcp-adaptor.config` + `.status.json` 文件元数据 + 官方桌面端 `127.0.0.1` MCP（默认关闭；需客户端运行且已登录） |
| Qoder | `~/.qodo-ai/sessions/*.jsonl` |
| QoderWork | `~/Library/Application Support/Qoder/SharedClientCache/cache/db/local.db` |
| Kimi Code | 默认读取 `~/.kimi-code`、旧版 `~/.kimi` 和桌面应用数据目录下 `kimi-desktop/daimon-share/daimon/runtime/kimi-code/home` 的会话日志。额度由 CLI 登录态查询 `api.kimi.com/coding/v1/usages` |
| Muse 桌面版 | 在「设置 → 显示卡片」打开 Muse。首次使用在 Muse 主聊天发送一次 `/usage on`，已开启可跳过。Tokei 从本机缓存自动统计 Token 和速度，历史保存在 `~/.tokei/muse_history.sqlite3`。无需辅助功能权限，关闭卡片即停止采集。 |
| Muse Code | `${TOKEI_MUSE_DIR:-~/.local/share/muse}/sessions/*/*/*/session.jsonl` |
| Command Code | `${TOKEI_CMDCODE_DIR:-~/.commandcode}/projects/*/*.jsonl` |
| Reasonix | macOS 和 Linux 默认 `~/.reasonix/stats/YYYY-MM-DD.jsonl`，Windows 默认 `%APPDATA%/reasonix/stats/` |
| TRAE Code CLI | `~/.trae/cli/{sessions,archived_sessions}/` 下的 `rollout-*.jsonl`，支持 `TRAECLI_HOME` 自定义目录，不含 TRAE IDE 和 SOLO |
| Qoder Desktop | `~/Library/Application Support/Qoder/SharedClientCache/cache/db/local.db` |
| QoderWork | `~/Library/Application Support/QoderWork/data/agents.db` |
| Qoder CLI | `~/.qoder/projects/**/*.jsonl` |
| Qoder CN | `~/.qoder-cn/projects/**/*.jsonl`（可用 `TOKEI_QODERCLI_CN_DIR` 覆盖） |
| ZCode | `~/.zcode/cli/db/db.sqlite` |
| MiMoCode | `~/Library/Application Support/mimocode/mimocode*.db` 或 `~/.local/share/mimocode/mimocode*.db` |
| DevEco Code | `~/.local/share/deveco/deveco*.db`（Windows：`%LOCALAPPDATA%\deveco`；可用 `TOKEI_DEVECO_DATA_DIR` 或 `DEVECO_STORAGE_ROOT` 覆盖） |
| Devin | Token：`~/.local/share/devin/cli/sessions.db`；额度：`~/Library/Application Support/{Devin,Windsurf}/User/globalStorage/state.vscdb`（桌面端启动时写入的套餐缓存，落款取自 `logs/` 目录名） |
| MiniMax Code | Token：`~/.minimax/v2/sqlite/runtime-state.sqlite`（`local_runtime_token_usage`）；模型：同级 `observability/logs/runtime-*.log`；额度：macOS Keychain Token Plan Key + 官方 `coding_plan/remains` 接口（填 Key 后才查询） |

### 自定义会话日志目录

macOS 上打开「设置 → 显示卡片 → 自定义日志目录」，选 Pi、Qoder CLI 或 Qoder CN，再点「添加目录」。Pi 选择保存会话 JSONL 的目录，Qoder 选择 `projects` 目录或其父目录。额外目录和默认位置的用量合并到对应工具卡片。可为每种工具填写一个本机卡片别名，清空即恢复默认名称。别名不会写入同步数据或分享图。移除目录会停止读取，原文件和已经入账的历史统计都会保留。

三端也可以在已有的 `~/.tokei/config.json` 中加入所需字段。每种工具最多添加 8 个目录，请使用本机的绝对路径或以 `~/` 开头的路径。Windows 路径可使用正斜杠。

```json
{
  "pi_session_dirs": ["~/agents/research/sessions", "~/agents/writer/sessions"],
  "qodercli_session_dirs": ["~/work/qoder/projects"],
  "qodercli_cn_session_dirs": ["~/work/qoder-cn/projects"]
}
```

同一个 Qoder 目录请只选一个版本。Pi 只统计兼容 Pi 会话格式的助手用量记录。请选具体会话目录，避免扫描无关文件。目录设置仅存在本机。

### Gemini 多账户

运行多个已登录的 Antigravity 实例后，Gemini 卡片会显示每个可识别账户的额度和更新时间。同一账户的多个窗口共用一行。暂时离线的账户最多保留一小时的上次成功读数。多个账户同时显示期间，只有账户各自的额度可以直接比较，共用的周期曲线暂停记录。

如果不同 Gemini CLI 账户各有独立的日志目录，可在已有的 `~/.tokei/config.json` 中加入 `gemini_usage_profiles`。键是你想在卡片上看到的本机名称，值是该账户实际使用的日志目录。下例中的路径需要换成自己的路径。

```json
{
  "gemini_usage_profiles": {
    "工作": "~/profiles/work/.gemini/tmp",
    "个人": "~/profiles/personal/.gemini/tmp"
  }
}
```

每次刷新会按所选时段统计目录内的 Token。多个账户共用的会话、未绑定目录及仅存于历史账本的用量归入“未归属”。账户名称和分项用量仅保存在本机。


## 对比 CodexBar

| 功能 | Tokei | [CodexBar](https://github.com/steipete/CodexBar) |
|------|:-----:|:---------:|
| 支持工具 | 20+ | 40+ |
| Token 级用量分析 | ✅ | — |
| 成本估算（317 模型） | ✅ | 部分 |
| 数据面板（图表 + 热力图） | ✅ | — |
| 多时间维度 | 6 个 | — |
| 项目级追踪 | ✅ | — |
| 多设备同步 | ✅ | — |
| 年度回顾 | ✅ | — |
| 防休眠 / 久坐提醒 | ✅ | — |
| 需要联网 | 仅额度查询、更新等功能 | 是 |
| 需要登录 | 核心统计否；外部额度卡复用已有登录态/API Key | 是 |
| 数据来源 | 本地日志为主；可选额度 API | 远程 API |

> CodexBar 在提供商覆盖和配额可见性上表现出色。Tokei 更深入——核心 Token 分析、成本趋势、项目维度拆分与跨设备同步仍以本地日志为主；外部额度卡按需复用现有登录态。
> Cursor、Zed、Sub2API、z.ai 与 Antigravity 额度协议的实现参考了 CodexBar 对应 provider，并按 Tokei 的本地优先、显式开关和统一缓存模型重新实现。

## 更新日志

### Unreleased

- feat: Doubao Work 已缓存 Agent 会话统计，以及默认关闭的账号额度连接试验功能；支持 Mac / Windows 卡片、设置、分享和历史保留。Token、成本和速率继续保持缺失

- feat(provider): 新增 Cursor、Zed、Sub2API、z.ai / GLM 额度卡
- feat(provider-usage): Cursor 与 z.ai 新增账号 Token、按模型统计及 Dashboard 独立账号模型区
- fix(antigravity): 兼容新版会话库把生成时间迁移到 `steps.metadata` 后的 Token 解析
- feat(antigravity): 在现有 Gemini / Antigravity 卡片中读取本机 language server 额度
- privacy: 外部 Provider 默认关闭，API Key 存入 macOS Keychain，账号额度不进入 Git 同步快照
- feat(sync): 多设备同步时采用其他设备的 Claude 额度（本机读不到时用 peer 的，两边都有取更新的一份，按当前时间重算过期标记）

### v1.0.19

- feat: Codex 卡片显示可用重置卡数量、最近到期时间及完整北京时间列表
- feat: Grok Build 显示周额度、重置时间和分产品用量，菜单栏可选择 Grok 作为额度来源
- feat: 新增最近 7 天额度历史轨迹，每分钟记录一次本地快照
- fix: 补齐 Hermes 0.19 迁移后的历史与辅助用量
- fix: Codex 额度活动基线跨扫描间隙保持稳定，事件缓存拆分后刷新性能更平稳
- privacy: 重置卡仅缓存数量和到期时间；按天或最近一张到期后更新，未登录及接口失败静默降级

#### 社区贡献

- [**CherryLover**](https://github.com/CherryLover)：贡献 [Grok 周额度、重置时间与菜单栏额度来源 #34](https://github.com/cclank/tokei/pull/34)
- [**刘巍峰**](https://github.com/liuweifeng)：修复 [Hermes 0.19 历史与辅助用量 #36](https://github.com/cclank/tokei/pull/36)
- [**AMortalsOdyssey**](https://github.com/AMortalsOdyssey)：贡献 [额度历史轨迹 #37](https://github.com/cclank/tokei/pull/37)

### v1.0.16
- chore: 自动检查更新频率从 24 小时缩短为 6 小时

### v1.0.15

本版本吸收了 **12 个社区 PR** 的贡献，并完成了一轮安全、同步与性能加固。

- feat: 新增 Qwen Code、ZCode、MiMoCode、Oh My Pi 和 Grok Build 真实 Token 数据采集
- feat: Codex 支持按真实模型统计，兼容新版 Gemini CLI、OpenCode SQLite、OpenClaw 任务数据库和 Windows 日志路径
- fix: 修正 Codex 分叉会话重复累计、Claude Code 用量少算和 OpenClaw 任务状态识别异常
- fix: 自动同步调整为每 30 分钟，增强多设备同时提交时的 Git 同步可靠性
- security: 更新包增加域名白名单、SHA-256 校验、随机临时目录和安装失败回滚
- perf: 优化刷新缓存、SQLite 数据读取、数据面板预热及菜单栏紧凑布局

#### 社区贡献

- [**易良**](https://github.com/yiliang114)：贡献 [Qwen Code 支持 #25](https://github.com/cclank/tokei/pull/25)
- [**Orime**](https://github.com/orime)：修复 [Codex 分叉会话重复统计 #24](https://github.com/cclank/tokei/pull/24)
- [**Vuri**](https://github.com/vurihuang)：补充 [Oh My Pi 数据采集 #21](https://github.com/cclank/tokei/pull/21)
- [**刘巍峰**](https://github.com/liuweifeng)：贡献 [Codex 模型明细及 ZCode、MiMoCode #17](https://github.com/cclank/tokei/pull/17)、[Claude Code 去重修复 #18](https://github.com/cclank/tokei/pull/18)、[OpenCode SQLite 支持 #20](https://github.com/cclank/tokei/pull/20)、[多设备同步可靠性优化 #28](https://github.com/cclank/tokei/pull/28)、[Grok Build 真实 Token 采集 #29](https://github.com/cclank/tokei/pull/29)、[设置页与菜单栏布局优化 #30](https://github.com/cclank/tokei/pull/30)、[OpenClaw 统计及面板修复 #31](https://github.com/cclank/tokei/pull/31)
- [**yanglinzhen**](https://github.com/yanglinzhen1022)：修复 [新版 Gemini CLI 统计 #14](https://github.com/cclank/tokei/pull/14)
- [**阿**](https://github.com/proffitteoy)：贡献 [Windows 日志路径发现 #11](https://github.com/cclank/tokei/pull/11)

### v1.0.13
- feat: WorkBuddy 本地 JSONL 用量采集（Token、缓存、模型、成本、项目）
- feat: WorkBuddy 数据接入卡片、Dashboard、回顾、项目足迹和多设备同步
- feat: 各工具 token 按小时追踪（hours/day_hours），扩展作息分析维度
- feat: 菜单栏新增 6 种可即时切换并持久保存的图标样式（含自绘星轨）
- feat: 菜单栏新增双额度、单额度和仅图标模式，兼顾信息量与占用宽度
- feat: 自绘 Tokei 菜单栏标记和额度刻度环，移除重复时钟与通用符号
- fix: WorkBuddy 推理 Token 保持包含在输出中，避免总量重复累计
- fix: 恢复合并中误删的 _recalc_costs（本地价格表重算，防 GLM 等价格回退）

### v1.0.12
- feat: 开机自启动（设置页「登录时启动」开关）
- fix: Codex token 快照去重，避免重复累计
- fix: 同步配置只更新同步字段，保留 qoder_ide_enabled 等其他配置
- fix: 启动时落盘 Qoder IDE 开关状态

### v1.0.11
- fix: Codex 跨 rollout 去重，避免子代理和分叉任务重复累计父任务 Token

### v1.0.10
- fix: Codex 实时配额抓取（plan / 周配额 / 重置时间）
- fix: Codex 按时长检测配额窗口，跳过重复 token 快照
- fix: 多设备同步稳定性

### v1.0.9
- fix: 多设备同步按日期边界对齐，修正跨设备采集时差导致的 range 串台

### v1.0.8
- feat: 点击模型行展开详情（输入/输出/缓存读写/命中率/单价）
- feat: 回顾新增「Loop Engineering !!」「Loop滴神」成就（连续 24/7 活跃）
- fix: GLM 5.2 价格映射修复（不再按 Opus 价计算）
- fix: 同步数据成本自动修正（本地价格表重算对端模型成本）

### v1.0.7
- feat: Qoder 拆分为 CLI 和 IDE 两张独立卡片
- feat: Qoder IDE 数据采集（支持 VS Code / JetBrains 插件用量）
- fix: Qoder 分拆后数据模型和同步适配

### v1.0.6
- perf: 脚本性能优化 10 倍（6.5s→0.6s），CPU 占用从 ~22% 降至 ~1%
- fix: 首次加载失败自动重试 3 次，不再直接显示错误
- fix: Python 路径探测，解决 GUI 应用 PATH 缺失问题

### v1.0.5
- fix: 彻底消除外部 zstd 二进制依赖，根治 Gatekeeper 拦截问题
- fix: Swift 内置 CZstd 解压修复（帧边界精确定位）
- feat: 设置关闭工具卡片后菜单栏同步隐藏对应额度
- feat: 设置页手动检查更新按钮
- fix: 移除过时的 zstd 安装提示

### v1.0.4
- feat: 回顾支持时间周期筛选（今日/本周/本月/今年/全部），模型用量联动
- feat: 新增「永动机」成就（24h 全时段活跃）
- fix: 成就命名优化（俱乐部→先生）
- fix: Claude 额度条缺失时显示 zstd 安装提示

### v1.0.3
- feat: 主页顶部动态升级按钮，有新版本自动显示，一键升级
- feat: 24 小时自动检查更新
- feat: 品牌升级「時計」→「知度」(Token + Insight = Tokei)
- fix: Claude Desktop 配额条不显示（zstd 路径发现 + 二进制打包）
- fix: 下载超时保护（5 分钟）+ 失败自动恢复

### v1.0.2
- feat: 久坐提醒语音播报
- feat: 按模型显示 token 总量 + 缓存命中率
- feat: Hermes 多 profile 支持（`~/.hermes/profiles/*/state.db`）
- feat: 设置页 GitHub 链接按钮
- fix: 菜单栏无配额时兜底显示今日总 token 或品牌图标
- fix: 3 处文件句柄泄漏（Claude/Gemini/Pi 扫描）
- fix: Hermes「上周」数据缺失
- fix: OpenCode 成本纳入每日汇总

### v1.0.1
- fix: Claude Code 按 message ID 去重，修复重复计数问题
- fix: Claude Code 扫描 subagent/workflow 日志（之前遗漏）
- fix: Codex 额度过期后自动归零，解决刷新不及时问题
- feat: 设置页增加「检查更新」按钮 + "已是最新"反馈
- fix: 应用内自动更新支持

<a id="contributors"></a>

## 贡献者墙 · 2026

从[额度轨迹](https://github.com/cclank/tokei/pull/37)到[年度小票](https://github.com/cclank/tokei/pull/194)，谢谢每一位为 Tokei 写代码、试用新版本和反馈问题的朋友。

<p align="center">
  <a href="https://tokei.lanshuagent.com/contributors/">
    <img src="site/contributors/tokei-2026.webp" width="620" alt="Tokei 2026 贡献者墙，收录 38 个 GitHub 账号，点击进入互动版">
  </a>
</p>

[打开互动版，点击头像访问贡献者主页](https://tokei.lanshuagent.com/contributors/) · [下载高清海报](https://dl.lanshuagent.com/tokei/community/Tokei-Contributors-2026-12-25.png)

截至 [2026 年 12 月 25 日的主分支快照](https://github.com/cclank/tokei/tree/c609fca20889af5a5907381ae503ebdedc83f019)，图墙收录公开的提交作者、共同署名者和已合并 PR 的作者，按 GitHub 账号去重，排除自动化账号。

## Star History

<p align="center">
  <a href="https://star-history.com/#cclank/tokei&Date">
    <img src="https://api.star-history.com/svg?repos=cclank/tokei&type=Date" width="600" alt="Star History Chart">
  </a>
</p>

---

<a id="english"></a>

## English

Tokei is a **macOS menu bar app** that tracks usage, cost, and quotas across **20+ AI coding tools** in real-time. Usage analytics are local-first; optional quota cards reuse an existing local sign-in or an API key explicitly stored in macOS Keychain.

**Features:** Real-time monitoring (30s refresh, seven menu bar styles, three density modes) · Cost estimation (317 models, OpenRouter pricing) · Dashboard (daily chart, weekly heatmap) · Time ranges (today/week/month/year) · Project-level tracking · Multi-device sync (Git-based, Mac + Linux) · Annual Wrapped · Keep awake · Sit reminder · Privacy-first (local usage logs, explicit quota controls) · [Compare with CodexBar](https://tokei.lanshuagent.com#compare)

**Supported tools:** Claude Code, Codex CLI, Skydive (macOS), Gemini CLI / Antigravity, Grok Build account (formerly Cursor), Zed, Sub2API, z.ai / GLM, Grok Build CLI, Grok Bot, Doubao Work (cached Agent conversations and optional account quota), Qoder Desktop, QoderWork, Qoder CLI, Qoder CN, Hermes, ZCode, MiMoCode, DevEco Code, OpenClaw, Pi Coding Agent CLI, Prime Agent, WorkBuddy, WorkBuddy Intl., CodeBuddy Code, DeepSeek Harness, OpenCode, Qwen Code, Kimi Code, Muse desktop (macOS, opt-in via `/usage on`), Muse Code, Command Code, Reasonix, TRAE Code CLI 2.0, QwenWork, Devin, MiniMax Code

Meet [the contributors behind Tokei](https://tokei.lanshuagent.com/contributors/?lang=en).

For full documentation, visit [tokei.lanshuagent.com](https://tokei.lanshuagent.com).

## License

MIT

### GitHub Copilot 计量覆盖

Copilot 目前只统计可核实的输出（含推理），卡片、概览和分享标注 **Output only**。
推理是原始输出的子集，规范化为非推理输出 `out = rawOutput - min(rawOutput, rawReason)`，推理独立存储，已知总量 `out + reason` 只计算一次。
Premium Requests 独立展示，不推测剩余额度。输入、缓存读/写及完整 API 成本暂缓展示或计入总量；原始数字只作为本地缓存元数据保留。
输入/缓存包含关系仍待 runtime owner 确认，见 [SDK issue #2834](https://github.com/github/copilot-sdk/issues/2834) 和 [SDK PR #2837](https://github.com/github/copilot-sdk/pull/2837)。
reasoning 子集定义见 [官方 assistant.usage 文档](https://docs.github.com/en/copilot/how-tos/copilot-sdk/features/streaming-events#assistantusage)。模型、项目和账本也采用相同已知输出口径。

Copilot 同时发现 SQLite 与 JSONL 时，数据库有效用量行的全部会话 ID 优先；JSONL 只补充数据库未覆盖的会话。
物理路径会解析符号链接去重；不按时间或 token 相等推测来源重叠。数据库已覆盖的会话不会另外叠加 JSONL 用量或 Premium Requests。
