# TouchFish V5 离线授权（TOU-70–72）

这是服务器的功能授权，不改变客户端或第三方软件的开源许可证。未安装任何文件即为 **Community**，无需注册、激活或联网。`community_license.py` 只读取本机文件和时钟，不访问授权服务器、DNS、JWKS 或数据库。

| 能力 | Community | 有效 Pro |
| --- | --- | --- |
| 聊天、论坛、既有数据、手动编辑主题 | 保留 | 保留 |
| `ai_summary`、`theme_presets` | 关闭 | 开启 |
| `directory_listing` | 关闭 | 另须签发时绑定目录公钥，且目录独立验签 |

此表不替代用户权限、群组策略、服务器功能开关或目录审核。授权失效只改变能力判断，不删除或改写主题、配置、用户、群组、历史记录或既有摘要。已应用的配色仍可读写；预设仅是客户端编辑的快捷操作，不能根据历史色值判断用户是否用过预设。

## 签发与安装

1. 服主在**实例所在机器**取得现有 `res/<API 端口>/secret/pub.pem` 原始字节的 SHA-256 小写十六进制指纹（`sha256sum res/7001/secret/pub.pem`，与建服时显示的一致）。把指纹交给授权方；如需公开目录，再提交用于 M3 心跳签名的规范公钥字符串。均不需要提交私钥。授权方应通过可信渠道核对申请人有权使用这两个身份。
2. **仅在离线签发机**上使用独立的 Ed25519 密钥，勿复用实例 RSA、JWT 或目录签名密钥。以下示例假设已设置 `ISSUER`（公开名称）、`EXPIRES_AT`（未来 Unix 秒）、`INSTANCE_FP`、`DIRECTORY_PUBLIC_KEY`，且当前目录为受保护的签发目录。生成密钥只执行一次，不要覆盖原钥。脚本只需 Python 3.10+ 和项目已有的 `cryptography`。

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -aes-256-cbc -out issuer-private.pem
   openssl pkey -in issuer-private.pem -pubout -out issuer-public.pem
   python /path/to/issue_license.py --signing-key issuer-private.pem \
     --issuer "$ISSUER" --edition Pro --expires-at "$EXPIRES_AT" \
     --instance-fingerprint "$INSTANCE_FP" \
     --directory-public-key "$DIRECTORY_PUBLIC_KEY" > license.json.new
   ```

   不需要目录时**省略** `--directory-public-key` 整个选项；签发普通版可使用 `--edition Community`。私钥为 PKCS#8 PEM；加密密钥会交互询问口令。检查签发命令成功退出后才分发输出。永不向服务端分发私钥、口令，永不提交密钥或许可证文件。
3. 部署者从可信渠道单独固定签发方的 Ed25519 公钥（SPKI PEM），设置服务进程环境变量 `TOUCHFISH_LICENSE_PUBLIC_KEY` 为只读公钥文件的本地绝对路径，勿从请求、配置编辑接口、许可证或注册者获取信任根。把签发结果放入 `res/<API 端口>/license.json`，建议先写同目录临时文件再原子替换。使用启动环境变量需重启，之后同路径替换授权文件或公钥都会在下一次检查生效。轮换实例公钥或目录公钥需重新签发。
4. 检查 `GET /info` 的 `license` 和客户端「关于」页。未配置、读失败、超过 4096 字节、格式错误、签名不可信、版本或实例不匹配、到期（`now >= expires_at`）均返回 Community，`issuer=null`，所有增强能力关闭。检查文件位置、系统时钟、指纹和公钥后重新签发即可恢复。离线检查信任本机时钟和部署者；不提供实时吊销，也不能防止能修改程序、时钟或信任根的本机管理员。

## Wire 格式与调用点

文件为 UTF-8 JSON，顶层只有 `payload` 与 `signature`。签名是用 Ed25519 对 `b"TouchFish/license/v1\0" + json.dumps(payload, sort_keys=True, separators=(",", ":"), ensure_ascii=True, allow_nan=False).encode("ascii")` 签名后得到的标准带填充 Base64。拒绝重复字段、未知字段和非规范签名编码。`payload` 中全部字段都在签名内：

- `version` 固定为本服务 API 主版本 `V5`，`edition` 为 `Community` 或 `Pro`。
- `issuer` 是授权方公开显示名（1–80 个可打印字符，无首尾空白）。不要写入联系信息或其他隐私。
- `expires_at` 为 UTC Unix 整数秒，最大 253402300799；`instance_fingerprint` 为以上实例公钥指纹。
- 可选 `directory_key_fingerprint` 为 M3 规范公钥字符串 **原样 UTF-8 字节** 的 SHA-256 小写十六进制，不解码、不去空白、不改大小写。两侧须使用同一规范串。

`main.py` 在验证实例公私钥匹配后绑定进程默认身份；`web.main` 独立绑定每个 Flask 应用。独立 worker 也需在启动时用已核验的实例公钥字节执行 `community_license.bind(port_api, pub_pem)`（每个进程一个实例）。在 Flask 请求之外代另一实例执行任务时不可借用进程默认身份，应进入对应的 `app.app_context()`。

- AI：服务端接单时及后台任务真正执行前均调用 `community_license.has_feature("ai_summary")`，失败即跳过生成，不能据此屏蔽历史数据。
- 主题：管理查询与 `/info` 返回相同的只读授权摘要。Flutter 仅在 `license.features.theme_presets` 明确为 `true` 且是有效格式的 Pro 时展示快捷入口，点击时再向所选服务器刷新一次；失败不应用。无授权也可使用原主题保存接口。
- `has_feature(name)` 在调用时返回 `bool`；基础名称 `chat`、`forum`、`basic_theme` 不走授权 I/O。未知名称默认拒绝。不要在导入时或任务排队时缓存判断结果。`/info` 只是界面提示，不是可信证明。

## M3 目录接入契约（由目录集成方接线）

**发布端**：每次注册、续租或心跳前，先检查服主明确选择公开，再执行：

```python
import community_license

proof = community_license.directory_proof(public_key)  # 含本机实例、版别、到期及目录公钥检查
if proof is not None:
    heartbeat["license_proof"] = proof  # 原样 JSON 字符串，不是对象
    # 将该字段连同公钥、站点地址、时间戳、一次性挑战等纳入 M3 心跳签名。
```

`has_feature("directory_listing")` 可用于本地开关，但仅它为真仍不足以公开。没有 proof 时不要申请或续租公开条目。授权证明只通过受保护的目录协议传输，不能写入公开结果、`/info`、日志或错误信息。

**目录端**：用目录运营者独立配置的 `TOUCHFISH_LICENSE_PUBLIC_KEY` 验证授权，绝不接受注册者提供的签发公钥。先按 M3 校验心跳签名、密钥持有、地址归属、时效和防重放，再使用**刚才验签用的同一规范公钥**，不能另取一个客户端自报公钥：

```python
allowed = community_license.verify_directory_proof(
    heartbeat.get("license_proof"), authenticated_public_key
)
```

`False` 不得新增、续租或展示。`True` 也只表示已获该公钥的目录能力，仍须满足审核、同意公开等独立条件。目录端不可用自己的 `has_feature()` 代替来访者证明。把证明保存在非公开字段，在列表/搜索/详情输出前用记录绑定的公钥重新验签、检查过期及租约；不要让旧缓存或旧记录延长资格。下架不删除社区数据。直接连接、自建社区和普通聊天不依赖目录能力。

## 本地回归

```sh
python -m pytest tests/test_community_license.py tests/test_theme_config.py
cd client
NO_PROXY=localhost,127.0.0.1,::1 no_proxy=localhost,127.0.0.1,::1 \
  flutter test test/community_license_test.dart test/theme_editor_screen_test.dart
```
