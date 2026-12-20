# 社区目录协议 v1

目录是**可选、独立的发现服务**，不在聊天服务器的 `web.py` 中挂载。它只返回社区公开资料；没有登录、用户、消息、管理写接口或聊天请求信封。目录码不是注册邀请码，也不是访问凭证。已保存社区及手填地址均可直接连接，不应依赖目录在线。部署、审核、构建参数和轮换见[自托管指南](../directory.md)。

## 只读 HTTP API

使用 HTTPS、UTF-8 JSON，不带账号、Cookie 或 Authorization。响应 `Cache-Control: no-store`。

- `GET /directory/resolve/<code>`：成功 `200`，直接返回下表的单个对象（无外层包装）。接受 ASCII 大小写，8–10 位 Crockford Base32，即 `0-9A-HJKMNP-TV-Z`，不含 I、L、O、U，不接受连字符。无效码 `400 {"error":"invalid_code"}`；不存在、待审核、下线统一 `404 {"error":"not_found"}`。**已审核但未公开列出的社区仍可按码解析。**
- `GET /directory/list`：`200 {"records":[…],"next_after":null}`。仅对 approved、主动 `--listed` 且通过本地策略（默认要求绑定公钥和 HTTPS 地址的有效 Pro 证明）的社区，按码升序每页最多 50 条。`next_after` 非空时原样传给 `GET /directory/list?after=<next_after>`，不含游标本身。无效游标 `400 invalid_cursor`，策略或查询失败 `503 listing_unavailable`。各记录分别签名；分页信息及集合的完整性不在签名内。不要把缺席当成撤销或地址变更证明。

| 字段 | JSON 类型 | 含义 |
|---|---|---|
| `code` | string | 大写规范码，必须与本次请求匹配 |
| `name` | string | 1–80 个可打印 Unicode 码点，不全为空白 |
| `icon` | string | 空字符串，或 HTTPS 图标 URL；不随解析自动下载 |
| `base_url` | string | 社区 HTTPS origin，例如 `https://fish.example:7443`，无末尾斜杠或路径 |
| `public_key` | string | 该社区 `/get_rsa_pub` 的 RSA 公钥（2048–8192 位），规范 SPKI PEM，LF、每行 64 字符、结尾 LF；不是目录公钥，也不是 JWT 密钥 |
| `api_min_version` | integer | 最低社区 API 主版本，默认 5；V5 客户端只接受 1–5 |
| `issued_at` | integer | 目录每次响应时签发的 Unix 秒；不是注册时间 |
| `signature` | string | 64 字节 Ed25519 签名，标准 RFC 4648 Base64，保留 `=` |

URL 最多 2048 个 ASCII 字符，使用小写 `https://`，主机为 ASCII 名称、IPv4 或带方括号的 IPv6，可选端口 1–65535。禁止用户信息、查询、片段；图标路径字符可用 `A-Za-z0-9._~/%+-`。社区 URL 提交时可带一个尾斜杠，由目录去除。

## 验签与信任边界

1. 仅信任构建时带外配置的目录 Ed25519 公钥。解析请求限时 10 秒，禁止跟随重定向，非 200、响应体超过 16 KiB、UTF-8/JSON 错误、字段缺失、多余、类型错误或码不匹配均拒绝。不得从响应补充信任锚。
2. 去掉 `signature`，按 ASCII 字段名升序序列化其余七项；无空白、无 BOM、无尾换行，不转义普通非 ASCII 字符或 `/`，字符串内引号、反斜杠、换行按 JSON 转义。无 Unicode 归一化。签名字节为 `b"touchfish/directory/v1\n" + json.dumps(fields, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode("utf-8")`，不是 HTTP 原文字节或摘要。使用 Ed25519 直接验证，任一受信目录公钥匹配即可。
3. 校验内容和时间：`-60 <= now_seconds - issued_at <= 300`。保持时钟同步。签名不消除窗口内的重放风险，下线不会使已经签发的短时记录立刻失效。无论何种错误都不自动改签、不降级为未签名结果。
4. 共享[测试向量](directory-v1.json)包含 `record`、精确待签文本 `signed_utf8` 和 `directory_key`。将 `signature` 替换为 `rotated_signature` 即得同一记录在 `rotated_directory_key` 下的第二个向量。仅测试使用，固定时钟为 `record.issued_at`；**绝不能把测试公钥用作发布信任锚**。

### Flutter 调用方契约

`await DirectoryResolver().resolve(code)` 仅用于显式按码发现，成功返回不可变的 `DirectoryRecord`（`String code, name, baseUrl, publicKey`）。配置、内容、签名或时间失败抛 `FormatException`，网络、HTTP 或超时失败由调用者捕获。无自动缓存和后台改写。

- 按规范 `record.code` 查找已有社区。首次接受时在对应社区 profile 一并持久化 `record.baseUrl` 和 `record.publicKey` 的**原值**，而非目录 Ed25519 密钥。显示域名和公钥指纹供用户带外核对。
- 已有绑定先调用 `record.changedFrom(savedBaseUrl, savedPublicKey)`，URL 或 PEM 任一不相同即 `true`。必须先显示新旧差异、明确二次确认，再更新绑定或连接；拒绝、失败、取消时保留旧 profile、密钥和会话，不向新地址发送凭据。仅改名、换图标或轮换目录密钥不改变绑定。
- 连接时继续使用已接受的 HTTPS 地址和对应 RSA 信任绑定（`TfCrypto.rsaPublicKeyFingerprint` 可用于展示）。不可因 `/get_rsa_pub` 变化而静默覆盖。目录签名只证明目录声明；不代替 TLS 或社区端密钥校验。直连入口不实例化解析流程。
