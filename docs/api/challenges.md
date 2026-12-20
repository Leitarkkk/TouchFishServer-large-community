# 入群与好友验证问题

下列接口均为 `^ POST`，使用[通用加密、身份认证](main.md)；示例只列业务字段。推荐 `detail_error: true`，错误码见下。默认无题，保持原有[入群](group.md)和[好友](friend.md)行为。群与好友的题目、挑战和额度相互独立。

## 管理题目

| 作用域 | 读取 | 原子替换 | 权限和目标 |
| --- | --- | --- | --- |
| 群 | `/group/questions` | `/group/questions/update` | 必填 `gid`，仅该群群主或管理员 |
| 好友 | `/friend/questions` | `/friend/questions/update` | 只管理自己的题目，无需传目标；`target_id` 如传必须为本人 |

替换时提交完整的 `questions` 数组，顺序即展示和作答顺序。示例：

```json
{"gid": 42, "questions": [
  {"prompt":"我们在哪座城市？", "answer":"杭州"},
  {"prompt":"社团英文缩写？", "answer":"TF", "match_mode":"ignore_case"}
]}
```

读取和写入成功都只返回公开字段。例如：

```json
{"questions":[
  {"qid":"f0d7599d38e9eb972f561cd8af58c307","prompt":"我们在哪座城市？","match_mode":"exact"},
  {"qid":"62aaaf06faaa970ad351a11354673040","prompt":"社团英文缩写？","match_mode":"ignore_case"}
]}
```

- 每个目标 0–5 题；`prompt` 和 `answer` 均为非空字符串，最多 200 个 Unicode 码点，不能含 NUL。去除首尾空白后，`exact`（新增题默认）区分大小写，`ignore_case` 使用 Unicode casefold。
- 新增题不传 `qid`，必传 `answer`。修改、排序保留服务端给出的 `qid` 和 `prompt`，可省略 `answer` 沿用旧答案；修改匹配模式须重填答案。未知或重复 `qid` 会拒绝整批修改。漏掉旧题即删除；空数组清空。保存会作废该目标尚未提交的挑战，不重置额度。
- 服务端用服务密钥派生的 HMAC-SHA256 及独立 `qid` 计算摘要，逐题恒时比较。题目答案、用户作答、摘要、逐题结果均不通过接口或通知返回，管理员也不例外。服务端迁移须保留原 `jwt_secret`，更换该密钥后需重新设置答案。

## 申请与作答

1. 照常调用 `/group/join`（`gid`、可选 `message`）或 `/friend/add_friend`（`added`、可选 `req_word`）。配置了题目时，返回挑战而不立即加入、建好友关系或发起待审申请。群只在 `open`、`approval` 下允许自助答题，不能越过 `invite`、`admin_invite`、群容量限制或拉黑。邀请接口不变。

```json
{"challenge":"e63b85752a66133a7c63b4f544ea3eb7120f61ad9075b037ad0b92f16a71cdfb",
 "expires_at":1893456000.0,"attempts_remaining":5,
 "questions":[{"qid":"f0d7599d38e9eb972f561cd8af58c307","prompt":"我们在哪座城市？","match_mode":"exact"}]}
```

2. 取得挑战后，在 10 分钟内向 `/group/join/answer` 提交 `gid`，或向 `/friend/answer` 提交 `added`，并把 `challenge` 原样作为 `cid`。`answers` 按返回顺序一题一项；或仅传 `manual: true` 直接申请人工审核，不能同时传 `answers`。沿用首次请求的留言。

```json
{"gid":42,"cid":"e63b85752a66133a7c63b4f544ea3eb7120f61ad9075b037ad0b92f16a71cdfb","answers":["杭州"]}
```

3. 全对返回 `{"pending":false}`。成功加入通知群主及管理员 `group.join.auto`（`meta.gid`），已有待审申请同步转为已通过；好友关系立即生效并通知对方 `friend.accepted`。答错任一题或选择人工审核，返回 `{"pending":true,"attempts_remaining":4}`（群另带 `rid`），进入原有待审流程；首次创建时通知 `group.join.request` / `friend.request`，重复申请更新而不重复提醒。入群申请的 `answers_json` 仅记录提交摘要，不存明文。

4. `expires_at` 为 Unix 秒。每个申请人对每个目标每滚动小时最多 5 次，领取占用额度，提交后从提交时计时；初次响应的 `attempts_remaining` 包含当前机会，待审响应不含已用机会。挑战绑定申请人、目标和作用域，只能使用一次，重复领取会使前一次失效。答错后可在有额度时重新申请来领取新挑战，原申请仍可人工审核。

### 详细错误

| HTTP | 错误码 | 说明 |
| --- | --- | --- |
| 400 | `VALIDATION_INVALID_REQUEST` | 题目、答案或目标格式不符 |
| 403 | `PERMISSION_DENIED` / `FRIEND_BLOCKED` | 无权限、仅邀请或已拉黑 |
| 409 | `CHALLENGE_INVALID` | 已提交、过期、目标不符或题目已更新，须重新申请 |
| 429 | `RATE_LIMITED` | 额度用尽 |

其余错误和功能开关同原接口。客户端应先检查 `error` 和 `challenge`，只有明确收到 `pending: false` 才展示已加入/已成为好友。
