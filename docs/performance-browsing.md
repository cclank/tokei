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

## 后台刷新时浏览设置页

本轮与 `2de1c31` 比较。在 Linux Chromium 生产构建中打开设置，加载七天的 10,080 条分钟记录。每轮加入一个新分钟，在同一分钟更新额度，并做一次读数未变的采集。随后滚动设置页并用页脚刷新按钮触发与定时器相同的刷新函数。采集器和文件存储均用内存数据模拟，每次刷新都经过实际的界面、采集响应解析和历史记录代码。[基线提交](https://github.com/astkaasa/tokei/commit/2de1c3158ff27a3296c33e6d88f95e05718dc6d4)

| P95 耗时 | 正常 CPU，上一版 → 本版 | Chromium CPU 降速 4 倍，上一版 → 本版 |
| --- | ---: | ---: |
| 新增一分钟的历史记录 | 5.8 → 1.2 ms | 24.5 → 3.8 ms |
| 更新同一分钟的历史记录 | 5.8 → 0.8 ms | 34.1 → 2.6 ms |
| 读数未变的采集 | 0.2 → 0.1 ms | 1.5 → 0.7 ms |
| 设置页点击刷新至历史数据就绪 | 11.4 → 6.9 ms | 61.3 → 19.6 ms |
| 上一项加上模拟的 IPC JSON 打包 | 14.9 → 11.0 ms | 80.3 → 45.7 ms |
| 每次刷新期间最长的动画回调间隔 | 18.3 → 18.1 ms | 61.4 → 45.7 ms |

每个版本在每档 CPU 下独立运行三轮，每轮预热 8 次后采样 65 次。表内取三轮 P95 的中位数，第二轮对调两版的运行顺序。动画回调从滚动和点击前持续记录到刷新完成后的下一帧。完整文件约 1.9 MB，表中单列了它作为桌面命令参数打包时的成本。原生 IPC 传输、磁盘写入、在线额度服务和实际显示器呈现均需实机测量。

短历史另外从 60 条记录开始测了 80 次。设置页刷新至历史就绪的 P95 从 3.9 变为 4.9 ms，刷新期间最长动画回调间隔从 17.9 变为 17.6 ms。这种数据量下没有测到稳定收益。

桌面 Web 界面现在会缓存已结束小时的 JSON 片段。每次写入前检查记录是否仍相同，过期记录、同分钟合并及系统时钟回拨引起的修改均按新内容写入。缓存额外占用内存，主要是七天记录的编码文本和引用。不超过 180 个采样点的小文件直接编码。前端按顺序保存完整的 v1 文件，一次写入失败后，后续采集会重试。macOS 版本同步减少了过期记录扫描，以及过期清理和新增记录时重复通知界面的问题。

各对照组最终保存的全部字段经规范化后 SHA-256 一致。测试还覆盖旧格式数据、并发排队、回拨插入和改写历史分钟、只有模型基线改变，以及写入失败后的重试。macOS Swift 源码经过语法检查，原生耗时待实机验证。

将对照工作树检出到 `2de1c31` 并构建两个版本，然后运行本版仓库中的脚本。

```sh
for checkout in ../tokei-previous .; do
  python scripts/benchmark_gemini_tabs.py "$checkout" --refresh-history --samples 65
  python scripts/benchmark_gemini_tabs.py "$checkout" --refresh-history --cpu-rate 4 --samples 65
  python scripts/benchmark_gemini_tabs.py "$checkout" --refresh-history --history-minutes 60 --samples 80
done
```

## macOS 原生额度图表的数据准备

这一轮针对 SwiftUI 的额度曲线页。上一版的 `makeFrame()` 在视图重新求值时，会重新生成可见范围的图表数据、查找整周最近的额度回升，并重新汇总每日消耗。展开旧订阅周期也能触发这条路径。每日汇总原先逐条查本地零点，读数下降时还会为上一条记录再查一次。[对照提交](https://github.com/astkaasa/tokei/commit/cce382d41444bcccf4aedc48ee5913376b1e4afb)

用生产 Swift 源码在 Linux x86-64 上编译运行，Swift 6.0.3，开启 `-O`。样本为跨纽约秋季夏令时切换的一周，共 10,080 条分钟记录。每组做三次独立运行，每次预热 5 次、采样 40 次。表内为各轮 P95 的中位数。

| 数据准备操作 | 上一版 | 本版 |
| --- | ---: | ---: |
| 新历史快照，查看 Codex 最近 24 小时 | 88.78 ms | 5.68 ms |
| 新历史快照，查看 Gemini 周额度最近 24 小时 | 92.15 ms | 8.70 ms |
| 快照相同，Codex 在 1 小时与 24 小时之间切换 | 86.75 ms | 2.42 ms |
| 快照相同，Gemini 周额度在相同范围之间切换 | 89.57 ms | 0.77 ms |

新快照组每次使用相同的记录创建冷缓存。重复请求相同工具、窗口和可见数据时，两组查询的缓存命中耗时均低于 0.01 ms。计时覆盖准备曲线、回升事件与每日汇总，排除了文件读取、界面布局和图表绘制。macOS 使用 Darwin Foundation 和 Swift Charts，原生界面的帧时间仍需在 Mac 上实测。

每次历史内容变化都会替换快照，包括改写同一分钟。缓存只保留最近一次可见范围的曲线、一组每日汇总和一次回升查询。可见范围以第一条实际入选的记录为准，图表横轴继续使用当前时间。切换查看跨度可以复用全周汇总，换时区会重新计算自然日边界。每日汇总按天计算本地零点，兼容乱序输入与长采样空档。另两处优化是将 Antigravity 周期窗口的选择移出逐行过滤，以及让数据面板的周视图按日期直接取用量和费用。

对 Codex、Claude 和 Antigravity 的混合样本逐项比较了新旧结果，覆盖缺失窗口、乱序输入和四个时区，曲线、标记、事件与日汇总输出一致。Mac 实机上最值得单独计时的是一周稠密曲线的 Swift Charts 绘制，以及菜单栏弹窗尺寸缓存失效后的布局测量。一周曲线会逐个创建折线和活动标记，弹窗最多会为六个时间范围创建测量视图。

在仓库根目录运行以下命令可以在 Mac 上复测相同的 Swift 数据路径。两版共用相同的分钟记录类型、二分查找和测试数据。

```sh
out=$(mktemp -d)
src=Tokei/Sources/Tokei
git show cce382d:Tokei/Sources/Tokei/QuotaHistoryProjection.swift > "$out/PreviousProjection.swift"
swiftc -O -D BASELINE "$src/QuotaHistoryPoint.swift" "$out/PreviousProjection.swift" scripts/benchmark_swift_quota_history.swift -o "$out/previous"
swiftc -O "$src/QuotaHistoryPoint.swift" "$src/QuotaHistoryProjection.swift" scripts/benchmark_swift_quota_history.swift -o "$out/current"
"$out/previous" 40
"$out/current" 40
```

## macOS 原生周曲线与菜单栏弹窗

macOS 15 及以上用 Swift Charts 的 `LinePlot` 和 `PointPlot` 按额度窗口批量绘图。每个有数据的窗口提交一条阶梯线，活动、最新值、回升分别提交有数据的点集。同一分钟兼具多种含义时只画一次，回升优先。macOS 13、14 和旧工具链仍用逐点绘图，复用相同的分组与译名。所有版本都保留原始分钟样本供悬停查询。

下表使用一周 10,080 条合成分钟记录，对照上一版应用交给 Charts 的折线和点。两版均另有一条最近回升的注释线，未计入表中。批量绘图仍要处理全部坐标。[对照提交](https://github.com/astkaasa/tokei/commit/57c73376110a7612a641243417b4cff1e3003a3b)

| 周曲线样本 | 旧版逐点标记 | macOS 15+ 批次 | 可悬停分钟 |
| --- | ---: | ---: | ---: |
| Codex，活动模型每分钟变化 | 20,160 | 4 | 10,080 |
| Antigravity 的 Gemini 周额度 | 10,180 | 3 | 10,080 |

打开菜单栏弹窗时，首页最多量六个时间范围。新版只创建一个 `NSHostingController`，给每个范围独立的视图身份，取最大自然高度，碰到屏幕上限即停止。若第一个范围就达到上限，两版都只量一次。换屏时，已量全范围或已知有页签能填满新屏幕，就可复用尺寸。停在额度页重新打开时，尺寸探针用同高的 235 点占位，也会跳过额度详情加载。实际页面和离屏截图继续绘图。

Linux x86-64、Swift 6.0.3、`-O`，同一 CPU 核交替运行新旧版本各五轮。每轮预热 5 次、采样 80 次，每次用全周记录创建新的快照。下表为五轮 P95 的中位数，计时包括曲线、最近回升和自然日汇总。Codex 样本还有一个直接收益，同一组活动模型会反复出现，现在每个原始模型名在一次投影中只需做一次去空白、转小写处理。

| 冷快照数据准备 | 57c7337 | 本版 | 加速比 |
| --- | ---: | ---: | ---: |
| Codex 周额度 | 22.70 ms | 6.63 ms | 3.43× |
| Antigravity 的 Gemini 周额度 | 13.61 ms | 11.43 ms | 1.19× |

两组的新旧校验和分别一致。原生应用全量 Swift 源码和弹窗测量回归用例通过 macOS 15.2 SDK 类型检查，目标为 arm64、最低 macOS 13。当前环境无法运行 AppKit，表中未计入图表绘制、弹窗打开和滚动帧时间。

在仓库根目录可复测同一组冷快照。

```sh
out=$(mktemp -d)
src=Tokei/Sources/Tokei
git show 57c7337:Tokei/Sources/Tokei/QuotaHistoryProjection.swift > "$out/PreviousProjection.swift"
swiftc -O -D PREVIOUS_SERIES "$src/QuotaHistoryPoint.swift" "$out/PreviousProjection.swift" scripts/benchmark_swift_quota_history.swift -o "$out/previous"
swiftc -O "$src/QuotaHistoryPoint.swift" "$src/QuotaHistoryProjection.swift" scripts/benchmark_swift_quota_history.swift -o "$out/current"
"$out/previous" 80 --week
"$out/current" 80 --week
```

## macOS 项目足迹、仪表盘与设置

用 1,024 个合成项目、90 个不同的活跃日期比较 b5a8c7d 和本轮的数据准备。项目首屏组每次重建索引并查询，搜索组循环使用四个不同关键词。年热力图组模拟反复选择日期时重取同一网格的日期标签。模型名组在英文界面翻译 64 个不同的 ASCII 模型名。Linux x86-64、Swift 6.0.3、`-O`、纽约时区，两版使用同一个 CPU 核。每版跑三轮，每轮预热 5 次、采样 40 次，下表为各轮 P95 的中位数。

| 数据准备 | b5a8c7d | 本轮 |
| --- | ---: | ---: |
| 项目首屏分组与最早日期，含新建索引 | 80.38 ms | 6.19 ms |
| 已加载项目后的搜索与分组 | 72.18 ms | 0.83 ms |
| 年热力图取 371 天的日期标签 | 1.168 ms | 0.0055 ms |
| 英文界面处理 64 个模型名 | 3.241 ms | 0.0180 ms |

基准保留了上一版项目排序、日期解析和热力图生成算法，翻译使用两个版本各自的生产源码与词表。四组新旧校验和一致。计时覆盖 Swift 数据处理。打开窗口、等待采集器、SwiftUI 布局及滚动绘制的耗时尚需 Mac 实测。

项目列表在后台解码后按活跃日期排序，并预存搜索用的小写名称和路径。视图按不同日期计算相距天数，同一日期的项目复用结果。置顶、搜索、跨午夜或更换时区会更新受影响的分组。重新进入正在加载的项目页会复用同一次采集。macOS 和 Linux 采集器把监听进程匹配到项目时，从工作目录往上查找最近的项目。没有候选项目时跳过两次 `lsof` 调用。

仪表盘按当前周期计算一次多设备日期过滤边界，复用模型统计生成条形图和汇总。选择热力图方格时可以直接查按日索引，复用已有的模型前八名和日历网格。模型名翻译仍优先精确查词，可能含有中文模板的文本才进入模板匹配。中文界面本来就会直接返回原文。

设置页打开时异步查询登录项状态。用户刚切换开关时，较早开始的查询无法覆盖新状态。弹窗测量跳过设置初始化和项目、仪表盘采集。后续值得用 Instruments 分别计时的是设置页打开时读取同步配置，以及项目页第一次运行 `--projects` 时的全量采集。Windows 项目页已有请求合并和缓存，查询变化时仍会过滤、排序并重新分组。上表只测 Swift 路径。

复测命令在仓库根目录执行。历史词表和源码一起解出，以便独立编译的旧版翻译器找到资源。

```sh
out=$(mktemp -d)
src="$PWD/Tokei/Sources/Tokei"
git archive b5a8c7d Tokei/Sources/Tokei/L10n.swift Tokei/Localization | tar -xf - -C "$out"
bench=scripts/benchmark_swift_native_pages.swift
swiftc -O -D BASELINE "$out/Tokei/Sources/Tokei/L10n.swift" "$src/TrailProjectIndex.swift" "$src/DashboardHeatmapDates.swift" "$bench" -o "$out/previous"
swiftc -O "$src/L10n.swift" "$src/TrailProjectIndex.swift" "$src/DashboardHeatmapDates.swift" "$bench" -o "$out/current"
TZ=America/New_York "$out/previous" 40
TZ=America/New_York "$out/current" 40
```

### 项目页取数、订阅历史和多设备同步

以 `f5caf18` 为基线，在 Linux x86_64 上分别运行两个版本内嵌在 macOS 客户端的 Python 启动器。每版使用独立的临时用户目录，包含 64 个项目、128 个会话文件、16,384 条 Claude 和 Codex 用量事件，订阅覆盖两个工具各 52 个周期。每个场景先预热两轮，再交替执行新旧版本各 40 次。耗时从启动子进程计到退出，包含进程启动、磁盘读取和结果输出。同步测试还包含写本机设备快照。单位为毫秒。

| 场景 | 基线 P50 | 本轮 P50 | 基线 P95 | 本轮 P95 | P95 加速 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 项目页首次打开，扫描清单在 60 秒内 | 161.70 | 76.01 | 189.13 | 93.14 | 2.03× |
| 项目页手动刷新 | 155.57 | 118.18 | 188.42 | 131.64 | 1.43× |
| 项目页首次打开，扫描清单已过期 | 177.60 | 126.32 | 209.82 | 147.52 | 1.42× |
| 全时间范围仪表盘 | 60.46 | 59.10 | 87.03 | 72.33 | 1.20× |
| 订阅历史，已有近期主刷新结果 | 123.47 | 100.87 | 155.98 | 129.30 | 1.21× |
| 多设备同步写快照，含五个时间范围 | 339.82 | 176.15 | 433.23 | 226.52 | 1.91× |

每轮都比较项目、仪表盘和订阅详情的完整 JSON，订阅详情跳过生成时间 `now`。同步比较生成文件里的整段 `_dashboard`。订阅样本覆盖了周期边界两侧的事件。测试限定了本地采集条件，SwiftUI 布局、AppKit 滚动、Git 网络传输、真实账户的额度接口均需另行计时。

- macOS 和 Windows 项目页首次进入可以读最近 60 秒内提交的扫描清单。所需分片损坏、旧格式、定价版本不一致、清单过期或手动刷新时，从本地会话重新采集，直接用本轮扫描结果生成项目列表。项目统计不需要额外查询在线订阅额度。本地监听端口仍在每次生成列表时查询。
- 订阅历史按工具汇总各周期需要细分的边界日期。整天用账本，边界事件按日分组后在相应周期内按时间戳归属。同步快照的每日成本和各时间范围共用一次 Codex 普通用量与 Reserve 分类，五个时间范围也共用每日项目集合。
- macOS 设置页在后台读取同步配置和检查目录，用户在等待期间修改设置或离开页面会使旧结果失效。已有相同间隔的自动同步定时器会继续运行，反复进入设置不会重排五秒后的首次同步。同步前的 Claude 缓存读取移到后台，快照子进程可读取主刷新已生成的字节码。
- 浏览器交互验证覆盖首次加载时连续点击刷新、合并为一次实际重扫、失败后保留项目以及重试成功。Swift 定时器验证覆盖保留原计划、修改间隔和关闭同步。

复测时从仓库根目录运行。

```sh
python scripts/benchmark_collector_pages.py --baseline f5caf18 --samples 40 --events-per-session 128
```

### 仪表盘摘要、连续活跃天数和项目搜索

以 `83df1bb` 为基线，在 Linux x86_64 上比较 macOS 客户端的 Python 启动器。样本有 64 个项目，Claude 和 Codex 各 16,384 条事件，Gemini 有 32,768 条事件。订阅详情使用双账户的合成 Antigravity 快照，并保留 Claude 和 Codex 各 52 个历史周期。新旧版本各预热两轮，再按交替顺序各测 40 轮，单位为毫秒。每轮校验页面返回的完整 JSON，订阅忽略生成时间，同步校验快照中的整段仪表盘数据。

| 采集器场景 | 基线 P50 | 本轮 P50 | 基线 P95 | 本轮 P95 |
| --- | ---: | ---: | ---: | ---: |
| 项目页命中近期清单 | 89.47 | 55.79 | 118.01 | 68.96 |
| 项目页手动刷新 | 191.98 | 195.27 | 241.12 | 227.61 |
| 项目页清单过期 | 182.34 | 187.19 | 219.17 | 205.86 |
| 全时间范围仪表盘 | 87.67 | 49.91 | 109.50 | 61.25 |
| 订阅历史 | 174.90 | 167.54 | 201.28 | 196.46 |
| 多设备本机快照 | 265.59 | 228.43 | 306.60 | 248.43 |

在这份样本上，仪表盘打开的扫描分片和清单合计约从 4.97 MB 降至 0.16 MB。指标按打开文件的大小累加，操作系统缓存会影响实际物理读取量。大型 Claude 和 Codex 会话新增包含项目和每日汇总的可选分片；事件去重、精确额度和定价仍使用原始缓存。仪表盘直接读 Gemini 日汇总。摘要与原始分片由同一个原子清单发布，旧版清单、摘要缺失或损坏均可读取原始分片。在同一份工作目录中追加一条 Claude 记录，额外写了一个 2,011 字节的摘要桶，清单增加 733 字节。桶的实际大小取决于会话分布。

macOS 仪表盘按主刷新和所选时间范围复用请求。预热后切回同一页可直接显示有效结果；采集期间若又完成主刷新，会为有需求的时间范围补取一次。其他范围的响应不会触发当前范围重新合并。额度页在后台读取之前保存的详情，主刷新先完成时保留新结果。

| 界面操作 | 基线 P95 | 本轮 P95 | 测量范围 |
| --- | ---: | ---: | --- |
| 合并多设备的连续活跃天数 | 40.86 ms | 1.24 ms | Swift Foundation，四年内 1,446 个活跃日期，60 轮，逐轮核对最长与当前连续天数 |
| 在 4,096 个项目中搜索 | 108.5 ms | 77.1 ms | Chromium 生产构建，4 倍 CPU 降速，交替输入两个查询各匹配一半项目，50 轮，计到匹配行更新 DOM |

连续天数来自采集器的本地日期。验证覆盖闰日、夏令时、非标准旧日期和损坏日期。项目搜索按快照建立日期顺序、分组和小写匹配字段，键入时只筛选，保留置顶和同日顺序。上表的 Swift 测量只计合并中的连续天数计算，浏览器测量计到 DOM 更新。两项都无法给出 macOS 真机的滚动帧率或线上 Gemini 账户刷新成功率。

复测采集器和浏览器时可用下列命令。浏览器对照需要两个版本各自构建好的 `windows/dist`，用同一份基准脚本分别传入两个工作目录。

```sh
python scripts/benchmark_collector_pages.py --baseline 83df1bb --samples 40 --events-per-session 256 --gemini-events-per-session 512
python scripts/benchmark_gemini_tabs.py . --project-search 4096 --cpu-rate 4 --samples 50
```

### 订阅历史的周期边界和后台采集

与上一轮 `b75b432` 比较。Linux、Python 3.12、64 个项目，Claude 和 Codex 各 16,384 条事件，Gemini 有 32,768 条事件。双账户 Antigravity 快照随本地数据一起加载。Claude 和 Codex 各有 52 个订阅周期，部分会话跨过重置时刻。每个场景使用桌面应用的采集器启动脚本，两个版本各预热两次，再交替测量 40 次。表内单位均为毫秒。

| 场景 | 基线 P50 | 本轮 P50 | 基线 P95 | 本轮 P95 |
| --- | ---: | ---: | ---: | ---: |
| 订阅历史，两个版本各自建立扫描缓存 | 158.17 | 76.27 | 205.09 | 92.83 |
| 订阅历史，从上一版原地升级缓存 | 155.73 | 86.59 | 184.62 | 112.07 |
| 项目页命中近期清单 | 52.48 | 54.19 | 64.52 | 65.10 |
| 项目页手动刷新 | 174.29 | 111.63 | 217.41 | 131.34 |
| 项目页清单过期 | 177.36 | 112.96 | 204.92 | 132.99 |
| 全时间范围仪表盘 | 43.63 | 43.23 | 54.31 | 47.15 |
| 多设备本机快照 | 246.33 | 178.89 | 304.33 | 225.44 |
| 本地采集，日志无变化 | 153.24 | 92.52 | 177.68 | 132.90 |
| 本地采集，每轮向同一 Claude 会话追加一次请求 | 193.79 | 184.58 | 215.36 | 215.19 |

订阅详情逐轮比较除生成时间以外的完整 JSON。项目、仪表盘和同步快照沿用上一轮的校验。采集场景核对 Claude、Codex 和 Gemini 的各时间范围用量，并断言每次追加的 800 个输入 token 都计入 Claude 总量。

Claude 在扫描时完成跨会话去重和侧调用计费，把事件时间、token 和成本按本地日期写入可选分片。订阅详情从这个分片读取周期边界的用量。升级前的清单、损坏的分片、变更的时区均可回读原始事件。普通扫描仍检查文件变更、更新滚动时间范围和核对持久账本。文件、定价或时区发生变化时会重新计算。样本中的额度分片合计 640,171 字节，追加一条记录后新写入的额度分片为 10,074 字节。

Codex 在写入事件文件时记录覆盖日期。订阅历史只需精确读取周期首尾的非完整自然日。文件只含其他日期且文件标识与索引吻合时，可跳过逐行解析。旧事件文件会沿用原有读取路径，重建文件时生成索引。额度百分比、账户和其他设备的数据仍在每次构建详情时计算。

复测分别使用下列命令。升级场景先用基线版本生成事件文件，再在同一数据目录运行新版采集器一次。

```sh
python scripts/benchmark_collector_pages.py --baseline b75b432 --samples 40 --events-per-session 256 --gemini-events-per-session 512
python scripts/benchmark_collector_pages.py --baseline b75b432 --samples 40 --events-per-session 256 --gemini-events-per-session 512 --refresh-workload
python scripts/benchmark_collector_pages.py --baseline b75b432 --samples 40 --events-per-session 256 --gemini-events-per-session 512 --upgrade-quota
```

这些计时覆盖 macOS 原生端也会调用的采集器。真实 Mac 的滚动帧耗时和 Gemini 在线刷新成功率需要分别在对应环境测量。


### 活跃会话采集和原生订阅页面切换

本轮与 `7f543b1` 比较。桌面采集器在同一台 Linux 机器运行。每组使用 64 个项目、Claude 和 Codex 各 16,384 条请求、Gemini 32,768 条消息。追加场景每轮向同一份 Claude 日志写入一条请求。侧调用场景每 8 条请求插入一次累计成本记录，合计 2,048 条，记录中还含有未出现在对话消息里的 Haiku 用量。各版本预热两轮后交替测量 45 轮，每轮核对结果。下表单位为毫秒。

| 采集器场景 | 基线 P50 | 本轮 P50 | 基线 P95 | 本轮 P95 |
| --- | ---: | ---: | ---: | ---: |
| 本地采集，普通会话无变更 | 94.15 | 87.67 | 118.56 | 104.90 |
| 本地采集，普通会话追加一条请求 | 191.63 | 144.66 | 210.36 | 175.08 |
| 本地采集，含侧调用记录、无变更 | 103.65 | 97.38 | 116.79 | 128.29 |
| 本地采集，含侧调用记录、追加一条请求 | 301.46 | 152.30 | 340.48 | 174.20 |
| 项目页命中近期清单 | 51.04 | 52.75 | 61.83 | 80.70 |
| 项目页手动刷新 | 109.90 | 104.42 | 123.57 | 125.74 |
| 项目页清单过期 | 107.97 | 108.10 | 134.85 | 123.17 |
| 全时间范围仪表盘 | 42.22 | 42.84 | 67.16 | 53.75 |
| 订阅历史取数 | 75.32 | 76.37 | 106.43 | 101.62 |
| 多设备本机快照 | 168.24 | 159.81 | 193.36 | 177.88 |

项目页命中近期清单的 P95 在这组对照中增加了 18.87 毫秒。另做 60 轮交替测量，在两版中分别计时本地监听端口查询，整次打开的 P95 为 76.49 → 71.89 毫秒，端口查询本身为 23.38 → 23.97 毫秒。项目页热打开的尾延迟仍有波动。含侧调用记录但日志无变更的采集 P95 也高于基线。

Claude 按消息或事件标识、同名侧调用、续接起点和父子代理关系检查会话间的依赖。独立会话可以复用上次已提交的日、小时、模型和额度统计。有关联的文件一起去重，保留被替换事件先出现的位置。定价、时区、依赖关系变化时重新计算受影响的数据。旧版扫描缓存可在下次刷新时原地建立新分片。Gemini 对目录做一次遍历并保留各配置根的匹配规则。在同一批 64 个会话上，目录枚举调用从 994 次减到 134 次，找到的文件列表一致。

原生额度曲线最多保留最近两组查询，同时最多保留一组超过 1,440 个采样点的曲线。新的历史快照会重新建立曲线，时区或日历变化会重算每日汇总。订阅周期随详情快照解码，在发布到主线程前按工具和 Antigravity 窗口分组排序。菜单栏也从当前周期中匹配额度重置时间。

| Swift 数据准备场景 | 基线 P95 | 本轮 P95 |
| --- | ---: | ---: |
| 24 小时曲线在 Codex 与 Antigravity 之间来回切换 | 8.7898 ms | 0.0007 ms |
| Codex 在 1 小时与 24 小时之间来回切换 | 0.4545 ms | 0.0006 ms |
| Antigravity 在 1 小时与 24 小时之间来回切换 | 0.4382 ms | 0.0006 ms |
| 312 个订阅周期，读取当前周期和折叠历史行 | 0.12925 ms | 0.00070 ms |
| 解码同一份 312 周期快照，含本轮新增分组 | 2.39850 ms | 2.47758 ms |

曲线基准使用一周的 10,080 个分钟采样，命中已访问的查询后计时只包含数据查找。两版的曲线、悬浮数据和日汇总校验值一致。曲线场景测量 80 轮，订阅分组和解码测量 200 轮。环境为 Linux 上的 Swift 6.0 优化构建，macOS 应用另做 arm64 类型检查。Mac 真机上的 SwiftUI 布局、图表绘制和最终帧耗时仍需单独测量。

```sh
python scripts/benchmark_collector_pages.py --baseline 7f543b1 --samples 45 --events-per-session 256 --gemini-events-per-session 512 --refresh-workload
python scripts/benchmark_collector_pages.py --baseline 7f543b1 --samples 45 --events-per-session 256 --gemini-events-per-session 512 --refresh-workload --cost-state-interval 8
python scripts/benchmark_collector_pages.py --baseline 7f543b1 --samples 45 --events-per-session 256 --gemini-events-per-session 512
```

在 macOS 可用相同脚本对比两个 Swift 版本。曲线程序传入 `80` 可测量首次构建和范围切换，传入 `80 --switch-tools` 可测量工具切换。

```sh
src=Tokei/Sources/Tokei
out=$(mktemp -d)
git show 7f543b1:$src/QuotaHistoryProjection.swift > "$out/PreviousHistory.swift"
git show 7f543b1:$src/QuotaDetail.swift > "$out/PreviousQuota.swift"
swiftc -O "$src/QuotaHistoryPoint.swift" "$out/PreviousHistory.swift" scripts/benchmark_swift_quota_history.swift -o "$out/history-before"
swiftc -O "$src/QuotaHistoryPoint.swift" "$src/QuotaHistoryProjection.swift" scripts/benchmark_swift_quota_history.swift -o "$out/history-after"
swiftc -O -D BASELINE "$out/PreviousQuota.swift" scripts/benchmark_swift_subscription.swift -o "$out/detail-before"
swiftc -O "$src/QuotaDailyCharts.swift" "$src/QuotaDetail.swift" scripts/benchmark_swift_subscription.swift -o "$out/detail-after"
"$out/history-before" 80 --switch-tools
"$out/history-after" 80 --switch-tools
"$out/detail-before"
"$out/detail-after"
```

## Claude 采集、项目列表和订阅峰值恢复

基线为 `138c291`。Linux 上使用应用内嵌的 Python 启动器，在两份隔离的用户目录里生成相同日志。Claude 和 Codex 各有 64 个会话，每个会话 256 条请求。Gemini 有 64 个会话，每个会话 512 条消息。每项先预热两次，再交替运行两版各 45 次。以下耗时均为毫秒。

| 操作 | P50 上一版 → 本版 | P95 上一版 → 本版 | P95 加速 |
| --- | ---: | ---: | ---: |
| 日志未变，含 2,048 条 Claude 侧调用累计记录 | 97.17 → 56.72 | 136.96 → 69.74 | 1.96× |
| 每轮追加一条请求，含侧调用累计记录 | 157.98 → 128.85 | 215.76 → 171.36 | 1.26× |
| 日志未变，只有普通请求 | 88.76 → 56.77 | 123.87 → 67.31 | 1.84× |
| 每轮追加一条普通请求 | 147.75 → 126.37 | 175.03 → 152.75 | 1.15× |
| 项目列表可读，命中近期缓存 | 50.57 → 32.88 | 64.52 → 36.96 | 1.75× |
| 同一次项目查询完成，含监听端口 | 56.28 → 55.39 | 70.03 → 66.58 | 1.05× |
| 订阅详情首次校正历史峰值 | 163.92 → 84.67 | 178.87 → 102.51 | 1.74× |
| 重开订阅详情，峰值已校正 | 168.52 → 86.67 | 201.84 → 102.16 | 1.98× |

Claude 在会话路径、日志签名、缓存版本、定价、时区和分片状态匹配时直接使用日汇总。一份独立的同规模样本中，Claude 的原始缓存有 5,177,463 字节，日汇总为 30,580 字节，采集专用的签名和文件状态为 9,583 字节。其他工具提交新清单时保留 Claude 的原始事件引用。有日志变化时重新检查会话间的依赖和去重结果。会话顺序相同时，只重新编码有变化或相互关联的原始事件分片。缺少新元数据的旧清单通过常规采集升级。另用同一用户目录对照升级、空闲和追加请求，采集 JSON 的全部 37 个顶层字段及其内容均一致。

macOS 项目页通过同一条管道先接收有序列表，再接收实时端口。基准分别从启动计时至读到首行和子进程退出，并逐项核对补齐端口后的列表。Swift 管道测试让写入端先发超过 100 KB 的列表，收到读取端的确认才继续发端口，也覆盖旧版单行输出。Mac 真机上的 SwiftUI 首帧及滚动帧耗时仍待测量。

订阅测试包含 10,080 个分钟采样和 Claude、Codex 各 52 个周周期。首次场景每次恢复原始锚点，重开场景沿用已校正的锚点。每次都启动独立采集进程，并核对除生成时间外的完整详情。采样排序后按半开区间定位两个边界，重置时刻的读数归入新周期。多设备账本及即时订阅读数仍按原路径读取。

另测 25 轮常规页面命令，项目手动刷新的 P95 为 126.81 → 90.02 ms，项目缓存过期后为 132.00 → 90.16 ms，多设备本机快照为 180.70 → 115.22 ms，未生成分钟历史时的订阅详情为 106.96 → 98.43 ms。全时间范围仪表盘在这组测试中为 47.86 → 52.51 ms。开发中曾将采集字段附在公共日汇总上，仪表盘的独立 80 轮对照 P95 为 59.37 → 77.13 ms。最终版将采集字段移入独立文件，仪表盘读取的日汇总字段与基线一致。再次独立运行 80 轮，P50 为 43.54 → 44.21 ms，P95 为 61.83 → 59.16 ms。

```sh
python scripts/benchmark_collector_pages.py --baseline 138c291 --samples 45 --events-per-session 256 --gemini-events-per-session 512 --refresh-workload --cost-state-interval 8
python scripts/benchmark_collector_pages.py --baseline 138c291 --samples 45 --events-per-session 256 --gemini-events-per-session 512 --refresh-workload
python scripts/benchmark_collector_pages.py --baseline 138c291 --samples 45 --events-per-session 256 --gemini-events-per-session 512 --project-preview
python scripts/benchmark_collector_pages.py --baseline 138c291 --samples 45 --events-per-session 256 --gemini-events-per-session 512 --quota-history
```

## 多账户刷新、跨日订阅取数和原生设置页

相对上一版 `8516f13`，在 Linux 上交替运行新旧两版。时间均为毫秒。双账户和跨日场景各测 35 轮，短会话升级场景测 30 轮，均另做两轮预热。

| 场景 | P50 上一版 → 本版 | P95 上一版 → 本版 | P95 加速 |
| --- | ---: | ---: | ---: |
| 双账户首个可用读数 | 293.51 → 62.21 | 320.78 → 72.92 | 4.40× |
| 双账户完整响应 | 303.37 → 302.68 | 337.30 → 318.56 | 1.06× |
| 跨 14 个自然日的 Codex 会话，订阅详情 | 121.44 → 85.15 | 138.70 → 112.04 | 1.24× |
| 普通短会话，升级后的订阅详情 | 101.75 → 103.72 | 128.28 → 122.52 | 1.05× |

双账户测试运行真实的采集器账户汇总和进程管道，用模拟实例控制响应时序。先提交的实例等待 250 ms 后超时，另一实例在 20 ms 后提供有效读数。计时从启动 Python 到管道首行可读，另测子进程退出。每轮核对相同的最终账户、额度和更新时间。macOS 主面板可在完整快照前显示新读数，也会显示有缓存的慢账户及其过期状态。中途的读数仅显示在用量卡片中，历史、设备同步和磁盘用量快照继续使用完整结果。旧采集器的单个 JSON 输出仍可读取。

订阅详情测试使用应用的 Python 启动器，包含 Claude 和 Codex 各 64 个会话，每个 512 条请求，另有 64 个 Gemini 会话，各 128 条消息。每轮逐项核对 104 个订阅周期及其余 JSON 字段，生成时间除外。另在 30 天、每天 128 条记录的会话里只取两个边界日，实际 JSON 解码行数从 3,840 降到 256。日期跳读使用同一个已打开文件的身份、字节偏移和物理行号，兼容重放前缀、时钟回拨造成的日期交错与追加。旧跨日索引每次常规采集迁移一个文件中的约 1 MiB，保留完整行，完成前继续使用旧读法。

macOS 设置页将打开时两次主线程供应商配置读取合并为一次后台读取。配置返回即可填写，钥匙串仍可继续加载。Swift 测试分别阻塞这两步，验证设置页打开可以先返回、用户已编辑的字段得以保留、较早的后台结果无法覆盖随后保存的设置。另用实际 Swift 管道读取器验证拆包、连续账户更新和大于 100 KB 的完整快照。macOS 应用通过 arm64 类型检查。这里的耗时不包含 Mac 真机 SwiftUI 布局、滚动帧和真实账号网络延迟。

```sh
python scripts/benchmark_antigravity_accounts.py --baseline 8516f13 --samples 35
python scripts/benchmark_collector_pages.py --baseline 8516f13 --samples 35 --events-per-session 512 --gemini-events-per-session 128 --codex-multiday
python scripts/benchmark_collector_pages.py --baseline 8516f13 --samples 30 --events-per-session 512 --gemini-events-per-session 128 --upgrade-quota
```

### 跨日采集、仪表盘重开与热力图切换

基线为 `b4b0abe`。Linux x86_64、Python 3.12.14，Claude 和 Codex 各有 64 个会话、每个 512 条请求，Gemini 有 64 个会话、每个 256 条消息。每个 Codex 会话横跨 14 天，每 8 条 Claude 请求有一条累计费用记录。使用 macOS 客户端的 Python 启动器，每个版本预热两次，再交替运行 60 次。时间包含启动子进程与生成 JSON，每轮比较完整返回值。活跃采集场景每轮向一个 Claude 会话追加一条请求。

| 操作 | 旧 P50（ms） | 新 P50（ms） | 旧 P95（ms） | 新 P95（ms） |
|---|---:|---:|---:|---:|
| 日志未变，本地采集 | 114.44 | 81.28 | 187.53 | 94.39 |
| 追加一条请求，本地采集 | 253.23 | 215.33 | 301.98 | 259.58 |
| 打开今日仪表盘 | 56.89 | 46.99 | 77.99 | 58.89 |
| 打开本周仪表盘 | 56.28 | 46.63 | 67.90 | 53.52 |
| 打开全部历史仪表盘 | 73.36 | 67.31 | 90.66 | 84.71 |

同一数据集另测了 32 轮订阅详情，核对 104 个周期以及除生成时间以外的完整返回值。P50 为 88.07 → 92.51 ms，P95 为 122.22 → 116.84 ms，两项指标方向不同。单独剖析追加一条 Claude 请求时的采集，读取扫描分片累计耗时约 170 ms，其中大部分花在 JSON 解码；这条路径还会读取其他会话的事件。

在相同的跨日样本上单独采集函数调用计数。日志未变时，`_ledger_values` 从 20,760 次降至 3,096 次，`_ledger_merge_sources` 从 375 次降至 45 次。Codex 普通和 Reserve 各自按来源对账。超过来源保留期的日期只有在所有保留字段完全匹配时才复用结果。切换到短周期时，仪表盘先按日期排除范围外的会话和账本记录。

原生仪表盘在后台解码时建立日期索引和本机模型排名。日期索引引用原始数组中的行号，各时间范围保留自己的快照。切换到多设备时仍然合并当前设备数据。周、月、年热力图共用日期缓存，换日、日历、语言区域或时区变化都会使缓存失效。月图、年图在内容完成布局后滚到最新日期，去掉了原来的 300 ms 定时等待。首页工具标签的测量与摆放共用尺寸和坐标。

使用 Swift 6.0.3 的优化构建，连续生成一次月图和一次年图的日期标签，每批预热后测 200 组，旧版和新版交替先运行，共五批，取各批分位数的中位数。已逐项核对新旧版日期和周首留白。此项计时覆盖 Foundation 的日期处理。SwiftUI 首帧、设置页切换和滚动帧时间仍需 Mac 真机测量。

| 月图加年图 | 旧 P50（ms） | 新 P50（ms） | 旧 P95（ms） | 新 P95（ms） |
|---|---:|---:|---:|---:|
| 每组新建缓存 | 1.172 | 1.183 | 1.486 | 1.361 |
| 已经打开过两种范围 | 1.176 | 0.009 | 1.361 | 0.009 |

复现命令在仓库根目录执行。

```sh
python scripts/benchmark_collector_pages.py --baseline b4b0abe --samples 60 \
  --events-per-session 512 --gemini-events-per-session 256 --cost-state-interval 8 --multiday-dashboard

bench_dir=$(mktemp -d)
src=Tokei/Sources/Tokei/DashboardHeatmapDates.swift
git show "b4b0abe:$src" > "$bench_dir/previous.swift"
swiftc -O "$bench_dir/previous.swift" scripts/benchmark_heatmap_switch.swift -o "$bench_dir/old"
swiftc -O "$src" scripts/benchmark_heatmap_switch.swift -o "$bench_dir/new"
"$bench_dir/old" --dates > "$bench_dir/old.json"
"$bench_dir/new" --dates > "$bench_dir/new.json"
cmp "$bench_dir/old.json" "$bench_dir/new.json"
for pair in 'old new' 'new old' 'old new' 'new old' 'old new'; do
  for version in $pair; do "$bench_dir/$version"; done
done
```

### Claude 活跃会话的增量采集

以 `88f5a32` 为基线，使用 macOS 客户端的 Python 启动器，在 Linux x86_64、Python 3.12.14 上计时。两个版本轮流先运行，固定在同一个逻辑 CPU，每个场景各预热两次。64 个 Claude 会话每 8 条请求有一个用户回合和一条累计费用记录。每次活跃刷新再向一个会话追加一个用户回合和一条请求，计时包含子进程启动、汇总和输出 JSON。

标准样本中，Claude 和 Codex 各有 32,768 条请求，Codex 会话跨 14 天，Gemini 有 16,384 条消息，采样 50 轮。大样本中，Claude 和 Codex 各有 131,072 条请求，Codex 使用基准的常规会话时间分布，Gemini 仍有 16,384 条消息，采样 35 轮。逐轮校验新旧版本的完整采集结果。

| 操作 | 旧 P50（ms） | 新 P50（ms） | 旧 P95（ms） | 新 P95（ms） |
|---|---:|---:|---:|---:|
| 标准样本，日志未变 | 76.47 | 75.38 | 84.33 | 87.62 |
| 标准样本，追加请求 | 233.14 | 106.65 | 278.14 | 122.76 |
| 大样本，日志未变 | 63.83 | 62.85 | 86.27 | 73.51 |
| 大样本，追加请求 | 618.99 | 117.48 | 654.10 | 144.04 |

追加请求的中位加速在标准样本上为 2.19 倍，在大样本上为 5.27 倍。

在相同绝对路径的标准样本上单独跟踪一次追加。Claude 原始事件分片从 47 个降至 1 个，对应 10,746,125 → 166,181 字节。额度事件分片从 16 个降至 1 个，对应 1,443,576 → 90,223 字节。新增的会话关联索引共 358,162 字节。把这些索引以及其他工具的分片和清单一起计入，本次打开的扫描缓存文件合计 13,407,862 → 1,835,647 字节。按打开的文件大小累加，系统文件缓存会影响实际物理读取量。同一对照还核对了仪表盘 JSON、订阅详情和同步快照的仪表盘部分。

采集器从索引核对消息标识、累计费用的起始时间和父子代理关系。一个会话在上次和本次采集中都独立时，只更新它所在的事件、额度与每日摘要分片，并保留原有顺序。会话从独立变为关联时，完整对账会复用刚解析的日志。旧版缓存的首次变动、会话增删、定价或时区变化仍可通过完整路径重算。新分片先写入，最后原子替换清单。测试覆盖了写入中断后重试、旧索引缺失、索引损坏和截短日志。刷新期间出现未读取的历史分片损坏时，下一轮仍会发现并重建该分片。

标准样本另独立测量 80 轮只读页面。订阅详情覆盖 104 个周期，比较时仅忽略生成时间。下表是子进程的数据就绪时间，macOS 真机上的 SwiftUI 布局和滚动帧时间需要单独测量。

| 操作 | 旧 P50（ms） | 新 P50（ms） | 旧 P95（ms） | 新 P95（ms） |
|---|---:|---:|---:|---:|
| 今日仪表盘 | 45.61 | 45.37 | 59.27 | 56.52 |
| 本周仪表盘 | 47.08 | 47.44 | 58.39 | 58.83 |
| 全部历史仪表盘 | 67.90 | 67.53 | 86.19 | 85.33 |
| 订阅详情 | 91.68 | 92.09 | 104.78 | 109.16 |

另一组测试先完成全部追加采集，再在带有新增记录的缓存上逐个测量页面，每个页面 50 轮。

| 操作 | 旧 P50（ms） | 新 P50（ms） | 旧 P95（ms） | 新 P95（ms） |
|---|---:|---:|---:|---:|
| 今日仪表盘 | 44.08 | 44.75 | 52.74 | 53.84 |
| 本周仪表盘 | 44.31 | 44.52 | 48.68 | 52.56 |
| 全部历史仪表盘 | 64.29 | 65.11 | 70.19 | 89.70 |
| 订阅详情 | 87.35 | 86.15 | 92.02 | 95.44 |

使用带有新增记录的缓存时，全部历史的 P95 从 70.19 ms 增至 89.70 ms。这一轮的加速集中在后台采集，页面数据就绪时间需分别看待。

文件跟踪显示，今日仪表盘在两个版本各打开 64 个扫描缓存文件，订阅详情各打开 74 个。两个页面都跳过会话关联索引。

复现命令在仓库根目录执行。Linux 上可在命令前加 `taskset -c 2` 来复用本次的 CPU 设置。

```sh
python scripts/benchmark_collector_pages.py --baseline 88f5a32 --samples 50 \
  --events-per-session 512 --gemini-events-per-session 256 --cost-state-interval 8 --multiday-dashboard --claude-turns
python scripts/benchmark_collector_pages.py --baseline 88f5a32 --samples 35 \
  --events-per-session 2048 --gemini-events-per-session 256 --cost-state-interval 8 --refresh-workload --claude-turns
python scripts/benchmark_collector_pages.py --baseline 88f5a32 --samples 80 \
  --events-per-session 512 --gemini-events-per-session 256 --cost-state-interval 8 --dashboard-periods --claude-turns
```

### macOS 月度和年度热力图绘制

月图显示 35 天，年图显示 371 天。旧网格为每个位置分别布局填色、选中边框和手势。新网格把同色格子合并成路径，一个 Canvas 最多填色五次。日期详情和选中框独立更新。额度周期、下载进度和登录项的订阅也已移到对应控件。

可在 Mac 上用同一份数据比较两种绘制方式。基准将整张网格以 2× 比例绘制到位图，核对每个格子的中心颜色，预热后交替采样 50 次，输出 P50 和 P95。计时覆盖网格构建和离屏绘制。面板首帧、滚动和切页的掉帧需要在运行中的应用上用 Instruments 测量。

```sh
src=Tokei/Sources/Tokei
out=$(mktemp -d)
swiftc -O -target "$(uname -m)-apple-macosx13.0" "$src/HeatmapGridLayout.swift" "$src/HeatmapFill.swift" scripts/benchmark_heatmap_render.swift -o "$out/render"
"$out/render"
```

### macOS 打开面板和切换宽度时的测量

宽版卡片页的离屏网格逐行累加高度。一旦已测部分达到当前屏幕上限，即可确定弹窗会被截到这个高度。显示中的网格仍测量和排列全部卡片。刷新后的第一次打开优先测上次量到的最高页签；若内容较短，仍检查其余时间范围。Gemini 账户预览更新会使旧尺寸失效。

设置页两栏宽度固定，内容高度取较高的一栏。尺寸探针先测左栏和共用的页头、页脚；左栏较短时再独立测右栏，取较大值。两次探针都保留另一栏的水平空间。首页和设置页直接向离屏 host 请求尺寸，省去显式的预布局。

在 32 张卡片、两列、行距 13 点、卡片高度按 100 至 260 点循环的固定样例中，792 点上限所需的显式卡片测量从 32 次降至 7 次。这是测量次数。Mac 上的下列基准对比完整与按屏幕上限提前停止的离屏布局，覆盖 2 张和 32 张卡片、792 和 6000 点上限，输出 30 次采样的 P50 和 P95。

```sh
src=Tokei/Sources/Tokei
out=$(mktemp -d)
swiftc -O -target "$(uname -m)-apple-macosx13.0" "$src/PanelPlacement.swift" \
  "$src/CardGridRows.swift" "$src/EqualHeightGrid.swift" tests/swift/PopoverPlacementCheck.swift -o "$out/panel"
"$out/panel" --benchmark
```

用 Instruments 的 os_signpost 工具录制真实打开和切页操作时，可按子系统 `com.tokei.app` 和类别 `Panel sizing` 筛选。`Measure panel` 记录一次缓存未命中的测量，`Fit candidate` 标出具体页签或设置栏。比较首帧时还需计入实际窗口的布局和显示。

### Gemini 历史累积后的本地刷新与订阅详情

以 `5ff13e3` 为基线，在 Linux 上用两份相同的合成数据分别启动新旧采集器。每种操作预热两次，再各采样 40 次。样例保留 5 万条 Antigravity 事件，包含三个模型系列，机器上已无对应的活动数据库。基准逐次比对 Claude、Codex 和 Gemini 的各时间范围用量，以及订阅详情中除生成时间以外的全部字段。

| 操作 | P50 旧版 → 新版 | P95 旧版 → 新版 |
| --- | ---: | ---: |
| 本地用量刷新 | 84.88 → 51.58 ms | 94.59 → 71.99 ms |
| 打开订阅详情，采集器返回数据 | 232.09 → 126.75 ms | 290.69 → 183.35 ms |

缩小到 500 条事件后，本地刷新的 P50 为 55.33 → 53.84 ms，订阅详情为 47.15 → 47.34 ms。样例中的主要收益随历史规模增长。另有回归测试覆盖活动数据库未变、另一个采集进程更新历史、历史文件损坏或删除，以及写入失败后重试。

原生标签基准对 52 个周期逐行格式化日期、时间、重置时间和精确计数。Swift 在 Linux 上以 `-O` 编译，两种实现交替运行 100 次并核对文本。复用格式化器使这批标签的 P50 从 9.025 ms 降到 0.257 ms，P95 从 11.321 ms 降到 0.354 ms。窗口首帧与滚动帧时间需在运行中的 Mac 应用单独采样。

```sh
python scripts/benchmark_collector_pages.py --baseline 5ff13e3 --samples 40 \
  --events-per-session 8 --antigravity-history 50000
src=Tokei/Sources/Tokei
out=$(mktemp -d)
swiftc -O "$src/L10n.swift" "$src/Model.swift" tests/swift/FmtTimeCheck.swift -o "$out/labels"
"$out/labels" --benchmark
```

### 五项独立对照

基线为 `106670c`。下表来自同一台 Linux x86_64 机器，各行仅计量对应操作。Windows 页面使用 Chromium 和生产构建，Swift 使用优化构建。

| 路径 | 输入与核对 | 测量结果 |
| --- | --- | --- |
| 回顾页每日项目 | 150 个会话，28 天，每天 8 个模型，按日比较全部项目名称 | P50 16.74 → 1.31 ms |
| Gemini CLI 日志解析 | 5,000 条带正文的消息，后段有 667 次回退，比较完整解析结果 | P50 72.63 → 36.57 ms，Python 跟踪的峰值内存 22.7 → 2.0 MiB |
| macOS 最近一次额度回升 | 一周 10,080 条 Codex 分钟读数。最近一次回升在第 10,001 条；另测整周没有回升 | 前者 P50 0.817 → 低于 0.001 ms，后者 0.801 → 0.010 ms |
| Windows 重新打开额度页 | 两个工具各 100 个模型，25 次切页，计时到目标控件完成布局 | P50 6.80 → 6.20 ms，P95 10.50 → 8.00 ms，滚动帧间隔 P95 为 16.7–16.8 ms |
| macOS 月图和年图数据准备 | 400 天账本，核对柱条数量、悬停日期、刻度间隔和三种工具的合计 | 年图 P50 原实现 10.18 ms，新快照首次 10.60 ms，同一快照重开 0.006 ms。月图依次为 0.85、1.02、0.004 ms |

原生图表测试覆盖跨午夜、夏令时、重复日期和时区变化。在 Mac 上可用下列命令记录 CPU 型号、系统版本和新快照与重开两组 P50、P95。计时范围为准备图表数据，SwiftUI 绘制与窗口首帧需要另行测量。

```sh
sysctl -n machdep.cpu.brand_string
sw_vers
out=$(mktemp -d)
swiftc -O Tokei/Sources/Tokei/QuotaDailyCharts.swift tests/swift/QuotaDailyChartsCheck.swift -o "$out/daily"
"$out/daily" --benchmark
```
