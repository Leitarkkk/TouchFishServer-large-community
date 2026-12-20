# 举报、人工复核和审计（M4 / TOU-65–69）

以下接口均为 **POST**，使用[通用请求信封和认证](main.md)。示例只列解密后的业务字段，实际还需 `token`（或服务器允许时 `uid`、`password`），建议带 `detail_error: true` 以取得结构化[错误](errors.md)。ID 必须是非负整数，首个 UID、FID、PID 可以为 0；所有时间均为 Unix **秒**。新表在启动时自动创建，SQLite 使用 `res/<port>/db/reports.db`，外部数据库使用既有 DSN。原有咨询、申诉和历史工单不迁移。

## 用户

### `/report/create`

可分别提交以下请求：

```json
{"target_type":"message","target_id":42,"reason":"垃圾广告"}
```
```json
{"target_type":"user","target_id":15,"reason":"冒充他人"}
```
```json
{"target_type":"post","target_id":8,"fid":0,"reason":"违规帖子"}
```

`target_id` 分别为 MID、UID、PID，帖子同时要求 `fid`。`reason` 去除两端空白后需 1–500 个 Unicode 码点，不允许 NUL。消息须未撤回且本人是私聊参与者或当前群成员；不可见和不存在都返回 404。服务端解析被举报者，忽略客户端指定的举报人、作者或处置状态。只读封禁不得创建举报。

成功：`{"success":true,"id":17,"status":"pending"}`。Flutter 消息长按/右键 → 举报 → 提交；用户资料、帖子详情点击旗标即可提交，帖子卡片也有「更多 → 举报」。说明可选，留空使用界面展示的默认理由。成功页可查看记录，或打开「账号 → 我的举报」。

### `/report/list`

仅返回登录者提交的记录，不能通过传他人 UID 切换。可选 `status` 为 `pending`、`processing`、`resolved` 或 `dismissed`。本页所有列表及导出统一按 ID 降序，`limit` 默认 50、范围 1–100；将返回的 `next_before` 作为下一页的 `before_id`，为 `null` 时结束。翻页保留原筛选条件。

```json
{"success":true,"reports":[{"id":17,"target_type":"message","target_id":42,"fid":null,"reason":"垃圾广告","status":"pending","created_at":1767225600,"handled_at":null,"action":null}],"next_before":null}
```

## 管理员（admin / root）

### `/admin/reports/list`

同上，可见全站，并附加 `reporter_uid`、`target_uid`、`source`（`user` 或 `moderation`）。自动复核没有举报人，`reason` 是下述原因码。消息和帖子若仍存在，返回当前 `preview`（最多 500 字），不从审计日志还原已删除正文。Flutter「管理 → 举报审核」展示 `status: pending`，可查看复核原因并处置。管理员需妥善保管私聊内容，不应将预览复制到处置理由。

### `/admin/reports/handle`

```json
{"report_id":17,"action":"mute","reason":"确认广告刷屏","duration_seconds":86400}
```

`reason` 必填，同举报理由长度限制。`action` 只接受：

- `delete`：复用消息撤回（清置顶/精华、附件引用和实时推送）或论坛删帖；不删除账号。
- `mute`、`ban`：复用处罚逻辑，对**原作者**禁言或只读封禁，不是完全阻断登录。沿用自罚、管理员层级限制及处罚通知，**被处罚人能看到理由**。`duration_seconds` 可传 1–2147483647，省略为永久；客户端提供 1、7、30 天。
- `dismiss`：不采取处罚，标为 `dismissed`。其余成功处置标为 `resolved`。

成功返回 `success`、`id`、`audit_id`。权限不符返回 403，参数无效 400，重复或并行处置返回 409。先在同一事务中独占 `pending` 记录并写入 `audit_logs` 意图，再调用内容库或处罚库，最后在同一事务落处置结果和状态。明确拒绝时记录 `rejected` 并恢复 `pending`。不同 SQLite 文件间不能保证分布式原子提交：崩溃或结果不明时保留 `processing`，管理员应核对 `processing` / `uncertain` 审计、实际处罚和内容状态后人工对账，不能盲目重试。

### `/admin/audit/export`

```json
{"target_uid":15,"actor_uid":2,"start":1767225600,"end":1767312000,"limit":100}
```

按被处置用户 `target_uid`、操作人 `actor_uid`、处置发起时间 `[start, end)` 组合筛选，均可选。返回 UTF-8 JSON，可经普通请求解密后保存。仅含举报处置事件，不含原始消息、举报正文、认证信息或云厂商响应。Flutter 在管理员队列右上角导出最近 24 小时或 7 天，可按被处置 UID 过滤；超过 1000 条时要求缩小范围，不保存截断文件。API 可继续分页。导出文件包含处置理由和账号 ID，需限制访问并按当地政策清理。

```json
{"success":true,"audit_logs":[{"id":3,"report_id":17,"actor_uid":2,"target_uid":15,"target_type":"message","target_id":42,"fid":null,"action":"mute","reason":"确认广告刷屏","duration_seconds":86400,"created_at":1767225601,"time_utc":"2026-01-01T00:00:01+00:00","outcome":"success","punishment_id":6}],"next_before":null}
```

## 可选云文本审核（默认关闭）

仅由服主在 `res/<port>/config.json` 加入 `moderation` 并重启。`enabled` 及 `send_text_to_cloud` 必须**同时为布尔 true** 才能调用云服务。启用前须完成告知、取得必要授权，确认合规区域、费用和数据处理约定；外发的是**新增明文消息正文（含私聊）**，不附带账号、群、会话标识或附件，正文自身可能包含个人信息。不要在配置文件、客户端、工单或日志中写入密钥。密钥从服务进程环境读取，使用最小权限账号；变更后重启。

按需安装一种官方 Python SDK，或在服务器虚拟环境运行 `python -m pip install -r requirements-moderation.txt`。示例保留 `send_text_to_cloud: false`，表示只进人工队列。确认授权后才改为 `true`，二选一：

- [阿里云 Green SDK](https://pypi.org/project/alibabacloud-green20220302/) `TextModerationPlus`（2022-03-02）：设置 `ALIBABA_CLOUD_ACCESS_KEY_ID`、`ALIBABA_CLOUD_ACCESS_KEY_SECRET`，使用已开通的 `region` 和 `service`。

```json
{"moderation":{"enabled":true,"send_text_to_cloud":false,"provider":"aliyun","region":"cn-shanghai","service":"chat_detection_pro","timeout_seconds":3}}
```

- [腾讯云 TMS SDK](https://pypi.org/project/tencentcloud-sdk-python-tms/) `TextModeration`（2020-12-29）：设置 `TENCENTCLOUD_SECRET_ID`、`TENCENTCLOUD_SECRET_KEY`，按控制台选择 `region` 和可选的 `biz_type`。SDK 接收 UTF-8 正文的 Base64 表示。

```json
{"moderation":{"enabled":true,"send_text_to_cloud":false,"provider":"tencent","region":"ap-guangzhou","biz_type":"chat","timeout_seconds":3}}
```

HTTP 与 WebSocket 走同一消息写入路径。开启时仅把非空 `plain` 消息的 MID 随消息事务写入 `moderation_outbox`；不回扫旧消息，不重复入队客户端重发，不等待网络。后台线程按 MID 顺序处理，已撤回内容跳过。`timeout_seconds` 默认 3，范围 0.1–30；超时不能保证取消已发出的 SDK 请求，迟到结果不会自动处置。只信任明确通过（阿里 `none`、腾讯 `Pass`），其余进入人工队列：`review`、`block`、`timeout`、`error`、`configuration`（未授权外发、密钥/依赖/配置异常）、`overload`（两个 SDK 调用都仍占用槽位）。**没有自动删帖、撤回或处罚**。

每实例一个消费者，吞吐不足时可能积压；监控 `moderation_outbox` 行数和待审数量。重启后继续消费，崩溃可能导致重复调用云服务，自动复核按 MID 去重。关闭 `enabled` 不再入队，也暂停未消费记录；切换供应商前请在关闭外发的人工模式下先清空待消费队列。离线测试：`python -m pytest tests/test_reports.py tests/test_moderation.py tests/test_moderation_sdks.py`，SDK 合约测试需装对应依赖，使用本地替身，不联系云端。
