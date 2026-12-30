# Qoder Desktop 的成员积分

Qoder Desktop 卡片上的 Token 来自设备上的 Qoder IDE 日志。组织用户可以另行开启「成员积分」，查看指定成员在**所有设备**上使用 Qoder IDE 的实际扣费。它与本机 Token 的范围可能不同。

个人版用户可以继续直接查看本地 Token。个人账号的共享余额还会受其他产品的用量影响，无法据此还原 IDE 的独立消耗。Tokei 不读取 IDE 登录凭据，也不尝试解密客户端数据。

## 组织管理员配置

先启用 Tokei 设置里的 Qoder Desktop。仅在获准访问组织账单的设备上配置成员用量查询。接口需要组织 API Key。请使用权限尽量小、设置有效期的专用密钥，遵循 [Qoder 的安全建议](https://docs.qoder.com/account/teams/openapi/api-key-security)，不要向成员分发组织密钥。

用密钥管理工具在以下个人目录中提供专用文件，推荐在运行时挂载。Tokei 不创建或改写这个文件。不要将密钥放入 Tokei 的 config.json、同步仓库、命令行或工单。

* macOS 和 Linux 用 `~/.config/tokei/qoder-ide-usage.json`。文件应归当前用户所有，权限为 `0600` 或 `0400`。
* Windows 用 `%LOCALAPPDATA%\tokei\qoder-ide-usage.json`。通过系统权限限制为当前用户可读。

五个字段都必填。请按照密钥所属区域选择 `region`。Tokei 不自动探测或跨区重试，不接受自定义服务器、软链接或硬链接。

| 组织区域 | region | 唯一请求主机 |
| --- | --- | --- |
| [国际站](https://docs.qoder.com/account/teams/openapi/usage) | `global` | `api.qoder.com` |
| [中国站](https://docs.qoder.cn/enterprise/usage-api) | `cn` | `api.qoder.com.cn` |

```json
{
  "enabled": true,
  "region": "global",
  "organization_id": "<组织 ID>",
  "member_id": "<成员 ID>",
  "api_key": "<由密钥管理工具提供>"
}
```

只向选定区域的成员用量接口发起 HTTPS GET。请求包含组织、成员、时间区间、IDE 来源和必要的分页参数，不上传会话、提示词或本地标识。关闭 Qoder Desktop 或撤下专用文件后，后续采集停止查询和展示。更改 IDE 登录账号时，组织账单仍以这里指定的成员为准，请一并切换或撤下配置。

## 如何读数

* 只统计 `source=IDE` 的折后 `credits`。按 `eventId` 去重，修订取较新的 `finishAt`。原价、CLI、QoderWork 和其他来源不参与计算。不会把积分换算成美元。
* 按事件开始时间和本地自然日汇总。每 30 分钟最多发起一轮后台刷新，先查今日、昨日，再逐步补查此前约一个月。实际余额、未结算费用和单次对话归属不在此接口的展示范围内。
* 明确扣费为零时显示 0。尚无账单时显示 —。所选时段有日期没有账单时标出「部分」，这也可能包含当天没有使用 IDE 的情况。超时、分页未完成或返回不一致时保留此前完整读数，过期后显示上次读取时间。
* 每页最多 100 条。今日和昨日合计最多查 8 页，历史补查最多 4 页。历史记录过多时，后续每轮从 6 天缩短至 3 天、1 天。超出上限时不会把前几页当作完整账单。
* 已获得的每日汇总保存在 Tokei 数据目录下的 `cache/qoder-ide/`，按区域、组织和成员隔离。缓存不保存密钥、邮箱、会话或事件明细。组织积分不参与设备间同步，也不计入 Token 汇总、费用排行或年度回顾。
