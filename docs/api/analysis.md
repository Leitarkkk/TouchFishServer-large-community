# 管理端群聊总结与健康统计（TOU-60–64）

仅服务器 `admin` / `root` 可访问，包括查询已有任务。群主或群管理员身份本身不够。POST 属于 [secret API](main.md)，以下为解密后的业务字段，另带 `token`（或在允许旧认证时带 `uid`、`password`）及 `detail_error: true`。GET 返回 JSON，需 HTTPS 或服务端已有的受信任明文卸载通道，只接受 `Authorization: Bearer <access token>`，不在 URL 传认证信息；响应禁止缓存。不能用 Bearer GET 时用对应加密 POST。

## 服务端配置（仅总结需要）

默认关闭。在 `res/<API端口>/config.json` 加入以下字段，再为服务端进程设置环境变量 `TOUCHFISH_AI_API_KEY`。也支持在受保护的 `ai_summary.api_key` 里配置密钥，环境变量优先。不要将密钥放入客户端、URL 或版本库。这些字段不通过 `/info`、主题接口或后台设置查询分发。

```json
{
  "ai_summary": {
    "enabled": true,
    "base_url": "https://api.openai.com/v1",
    "model": "gpt-4o-mini",
    "daily_quota": 20
  }
}
```

- `community_license.has_feature('ai_summary')` 必须为真；校验缺失、失败、配置缺失或禁用时，提交和轮询均返回 `403 ai_disabled`。不影响健康统计。
- `base_url` 不含用户信息、查询串或片段；仅支持 HTTPS（本机 `localhost`、`127.0.0.1`、`::1` 可用 HTTP）。使用 OpenAI 兼容的 `POST <base_url>/chat/completions`；不跟随重定向。模型须能按指令仅返回规定的 JSON，建议至少 16K 上下文。
- **数据边界**：只有管理员主动生成时，服务端才将指定群、指定时间内未撤回的普通文字按时间顺序发送给所选服务商；不附带用户资料，不发送私聊、文件或事件。文字本身可能包含个人信息。启用前应向成员说明处理范围、服务商及其留存政策。摘要是生成时的快照，之后撤回消息不会撤销已发出的请求或改写现有结果。不要直接据此作出处罚决定。

## POST `/admin/ai/summary` — 提交

```json
{"gid": 42, "days": 7}
```

`gid` 必填，非负整数，群须存在。窗口二选一：`days` 为最近 1–30 个 24 小时，默认 7；或同时提供 `start`、`end`（Unix 秒，左闭右开，不能晚于现在，跨度至多 30 天）。不能混用。HTTP 200 立即返回，例如：

```json
{"success":true,"job_id":"a162981baa5946af81b4268d6b2aac43","gid":42,"start":1767225600,"end":1767830400,"status":"queued","cached":false}
```

同群、同窗口（相同 `days` 或相同起止秒）、同服务地址与模型，复用排队中、运行中或完成未满 10 分钟的任务。此时 `cached: true`，保留原始时间边界，可能直接带 `result`。失败不复用。`daily_quota` 是 UTC 每日新任务上限，整数 0–1000，默认 20；已受理的失败、空任务也计入，复用不计。超过时 `429 ai_quota_exceeded`。最多同时 2 个执行、共 8 个未完成任务，满时 `429 RATE_LIMITED`。**队列、缓存、配额为当前服务进程内状态，重启清空，不跨进程共享**；多实例部署应在供应商侧另设费用上限。

## GET `/admin/ai/summary/<job_id>` — 查询状态

或 `POST /admin/ai/summary/status`，业务字段 `{"job_id":"…"}`。建议每 2 秒查询一次，串行轮询，终态后停止。`success` 表示查询本身成功，任务状态看 `status`：`queued` → `running` → `completed` 或 `failed`。终态可查 1 小时，未知/过期返回 `404 RESOURCE_NOT_FOUND`。

```json
{
  "success": true,
  "job_id": "a162981baa5946af81b4268d6b2aac43",
  "gid": 42,
  "start": 1767225600,
  "end": 1767830400,
  "status": "completed",
  "message_count": 201,
  "segments": 2,
  "result": {
    "topics": ["发版"], "questions": ["何时上线？"], "sentiment": "中性",
    "risks": [], "suggestions": ["确认日期"]
  }
}
```

- `message_count` 为原始文字条数，`segments` 为初次分段数量。没有文字时均为 0，四个列表为空，`sentiment` 为空字符串，不调用模型。
- 每段最多 200 条，另按紧凑 JSON 的 UTF-8 字节计量，用户输入至多 12000 字节（保守估算字节级分词上限）。超长消息按 Unicode 字符切分。每次请求 `max_tokens: 1024`，单个结构化结果至多 4096 字节；逐层两两合并，奇数末项直接进入下一层。最多 64 段；超过则失败，不静默截断。每次调用套接字超时 30 秒，任务提交 5 分钟后不再发起新调用。
- 超限、服务商异常、返回结构无效等产生 `status: "failed"`、`failure_code: "summary_failed"`，不回显服务商原文、请求或密钥。可缩小范围后重试。

## GET `/admin/health?days=7&gid=42` — 每日健康统计

或 `POST /admin/health`，业务字段 `{"days":7,"gid":42}`。不调用模型、不消耗额度。`days` 只能为 7（默认）或 30。指定 `gid` 统计该群，省略则统计全服群聊（不含私聊），响应的 `gid` 为 `null`。返回 `success: true`、`gid`、`days` 和按 UTC 日期升序的 `daily` 数组，包含今天截至请求时的统计。固定返回 7/30 行，缺失数据补零。单行示例：

```json
{"date":"2026-01-07","messages":12,"active":5,"new":2,"retention":0.5,"unanswered_questions":1}
```

- `messages` 排除撤回和事件，包含附件；`active` 为当日发言人数（按 UID 去重）。
- `new` 为现有成员的入群人数；全服口径为新增注册账号数。
- `retention` 为昨日发言者中今日也发言的比例（0–1），昨日无人时为 0，首日同样回查前一天。
- `unanswered_questions` 是启发式计数：普通文字去掉末尾空格后以 `?` 或 `？` 结尾，至查询时还没有同群其他用户显式引用回复。跨日回复计回提问日，不推断普通跟帖的语义。

通用错误：认证无效 `401`，非管理员 `403 PERMISSION_DENIED`，参数错误 `400 VALIDATION_INVALID_REQUEST`，群不存在 `404 RESOURCE_GROUP_NOT_FOUND`。测试 `python -m pytest tests/test_admin_analysis.py` 只连接进程内回环地址假服务，不使用真实密钥。
