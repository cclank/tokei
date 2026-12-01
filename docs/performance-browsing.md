# 全页面浏览与本地刷新性能

本轮与上一版性能分支 `3f89a8a` 比较。两版均在同一台 Linux 机器运行生产构建，使用 Chromium 154、Python 3.12、同一套合成数据和外部测试脚本。下表的 P95 是 95% 的操作能在多少毫秒内完成。倍数取上一版耗时除以本版耗时。[基线源码](https://github.com/astkaasa/tokei/commit/3f89a8a911bbc9ff0d71bf17bb5edc168207b800)

## 页面打开和滚动

主窗口为 900 × 850。数据包含 Codex 和 Gemini 各 200 个模型、3 个 Gemini / Antigravity 账户、200 个项目、371 天统计和 10,080 条分钟级额度记录。先访问页面预热，再往返每个子页面 100 次。计时从点击开始，直到目标页面的卡片、设置开关、图表或项目行可见并完成布局。首页数据合并了从四个子页面返回的 400 次操作。

| 操作 | 上一版 P95 | 本版 P95 | 加速 |
| --- | ---: | ---: | ---: |
| 返回首页 | 12.7 ms | 4.8 ms | 2.65× |
| 打开设置 | 28.0 ms | 8.7 ms | 3.22× |
| 打开数据面板 | 30.6 ms | 7.9 ms | 3.87× |
| 打开项目足迹 | 86.9 ms | 10.1 ms | 8.60× |
| 打开额度曲线 | 27.3 ms | 10.9 ms | 2.50× |

离开首页时保留模型展开状态。模型和项目列表先显示 20 项，接近列表末尾时继续加载，也可以点“展开全部”。项目搜索和排序覆盖完整数据集。设置页使用共享的布局观察器，并按偏好项更新控件。数据面板与额度历史复用仍有效的数据，额度曲线的浮层可以单独更新。

五个页面逐帧改变滚动位置时，两版的动画回调间隔 P95 都在 16.7–16.8 ms。主窗口切换“今日 / 本周”的布局耗时 P95 从 9.8 降到 4.9 ms，到下一次动画回调从 33.9 降到 16.9 ms。420 × 640 的托盘窗口用 16 个模型测得布局耗时从 6.9 降到 4.3 ms。设置页切换 Gemini 卡片开关从 3.1 降到 2.1 ms。

## Codex 和 Gemini 的 Token 与订阅额度

表内单位为毫秒，单元格按“上一版 → 本版”列出 P95。16 模型组每项 50 次，200 模型组每项 100 次。模型列表计时到第一批模型行出现，单行明细计时到首个模型的 Token 标签展开。额度曲线计时到鼠标移动后新位置的读数更新。

| 操作 | 每个工具 16 个模型 | 每个工具 200 个模型 |
| --- | ---: | ---: |
| Codex 展开模型列表 | 11.1 → 4.9 | 95.8 → 6.5 |
| Gemini 展开模型列表 | 12.3 → 3.9 | 62.8 → 4.6 |
| Codex 展开单行明细 | 5.2 → 1.8 | 8.9 → 4.5 |
| Gemini 展开单行明细 | 5.8 → 3.5 | 9.4 → 3.7 |
| Codex 订阅额度曲线读数 | 6.3 → 3.2 | 10.2 → 3.0 |
| Antigravity 订阅额度曲线读数 | 2.2 → 2.1 | 3.4 → 2.4 |

另行检查了滚动自动加载、两个工具的第 200 个模型及其明细、项目搜索和右键菜单、设置开关与跨窗口偏好同步、热力图键盘选择，以及两条订阅额度曲线。浏览器测试使用模拟采集响应，实际显示器呈现、原生窗口首开、真实账户在线刷新成功率和 macOS SwiftUI 帧时间仍待实机测量。

## 桌面本地采集

使用 100 个 Gemini 会话文件，每个文件 500 条消息。在缓存预热后运行 100 次 Windows / Linux 桌面所用的 Python 子进程命令，解析输出 JSON 并检查 Gemini 汇总。子进程计时 P50 从 256.82 降到 46.33 ms（5.54×），P95 从 317.23 降到 59.42 ms（5.34×）。两版的 Gemini 汇总 SHA-256 相同。单独测量同一进程内的热扫描，P50 从 3.73 降到 3.40 ms，P95 从 4.36 降到 3.95 ms。子进程测量范围限于本地日志，桌面 IPC、在线额度请求和界面绘制各有独立耗时。

## 复现

在本版仓库根目录运行。需要项目所用的 pnpm、Python Playwright 和 Chromium。脚本优先使用系统 Chromium，也可通过 `--browser` 指定。使用本版脚本分别驱动两个版本，确保测试动作一致。

```sh
git worktree add --detach ../tokei-previous 3f89a8a
for checkout in ../tokei-previous .; do
  pnpm -C "$checkout/windows" install --frozen-lockfile
  pnpm -C "$checkout/windows" run build
done
for checkout in ../tokei-previous .; do
  python scripts/benchmark_gemini_tabs.py "$checkout" --pages --models 200 --samples 100
  python scripts/benchmark_gemini_tabs.py "$checkout" --browse --models 200 --samples 100
  python scripts/benchmark_gemini_tabs.py "$checkout" --browse --models 16 --samples 50
  python scripts/benchmark_gemini_tabs.py "$checkout" --quick --models 16 --samples 100
  python scripts/benchmark_gemini_refresh.py "$checkout" --desktop --samples 100
done
```

## 后续优化：月度和年度 Token 柱状图

这一组与上轮提交 `0d9e2b5` 比较。上游 12 月 1 日发布的 `v1.0.59` 已包含在该基线中。本次改动覆盖额度曲线页的“1月”和“1年”视图。[上轮提交](https://github.com/astkaasa/tokei/commit/0d9e2b5b71a4babe15fab7da22857614b335dda7) · [上游发布说明](https://github.com/cclank/tokei/releases/tag/v1.0.59)

Linux Chromium 生产构建，900 × 850 窗口，每项预热后采样 150 次。常用账本大部分日期有用量，每 13 天留一个空白日期；稀疏账本每 15 天有一次用量。切换计时到图表完成布局，悬停计时到对应日期的浮层更新并完成布局。每次悬停都与输入账本核对日期和总量，也检查了空白日期。

| 操作 | 常用账本 P95，上一版 → 本版 | 稀疏账本 P95，上一版 → 本版 |
| --- | ---: | ---: |
| 切到 1 月 | 6.3 → 2.3 ms | 4.5 → 2.1 ms |
| 切到 1 年 | 12.6 → 3.1 ms | 6.4 → 2.3 ms |
| 1 月视图逐日查看 | 2.5 → 1.7 ms | 1.6 → 1.5 ms |
| 1 年视图逐日查看 | 4.6 → 2.0 ms | 2.1 → 1.5 ms |

鼠标移动时只更新浮层，切换时间范围时直接复用上方的订阅周期卡片。每种工具的柱子合并成一条 SVG 路径，空白日期保留自己的位置。横轴根据实际跨度安排刻度，稀疏账本也能控制刻度数量。macOS 的 Swift Charts 同样把悬停状态移到浮层中，原生耗时仍需实机测量。

复测时将上文的对照工作树改为 `0d9e2b5`，构建两个版本后运行下面的命令。时区覆盖夏令时切换，测试数据完全由本地生成。

```sh
for checkout in ../tokei-previous .; do
  TZ=America/New_York python scripts/benchmark_gemini_tabs.py "$checkout" --daily-charts --samples 150
  TZ=America/New_York python scripts/benchmark_gemini_tabs.py "$checkout" --daily-charts --sparse-ledger --samples 150
done
```
