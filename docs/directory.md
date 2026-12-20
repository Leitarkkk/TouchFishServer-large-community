# 自托管 TouchFish 社区目录

目录为独立进程，**直连不需要部署目录**。它不转发聊天流量，不读取社区的配置、用户、消息或 JWT 密钥；独立 SQLite 的 `communities` 表只含社区公开资料、审核状态和列出标志。解析、列表和验签规则见[目录协议 v1](api/directory.md)。

## 初始化

在仓库根目录以独立低权限账号操作，Python 3.10+。项目已有 `requirements.txt`；只部署目录时仅需下列依赖和 `directory_service/`、`invite_codes.py`。数据库和私钥放在 Web 根目录之外，不与社区共享。示例使用 POSIX shell：

```sh
python3 -m venv .venv
. .venv/bin/activate
python -m pip install 'Flask==3.1.3' 'cryptography==47.0.0' 'waitress==3.0.2'
umask 077
STATE="$HOME/.touchfish-directory"
mkdir -p "$STATE"
tfd() { python -m directory_service --db "$STATE/directory.db" "$@"; }
DIR_KEY=$(tfd keygen --key "$STATE/current.pem")
printf '%s\n' "$DIR_KEY"
```

`keygen` 生成独立的 Ed25519 私钥（未加密 PKCS#8 PEM，POSIX 0600，拒绝覆盖），只向 stdout 输出目录公钥。不要把私钥放入 SQLite、Git、构建环境或客户端。保护本地文件写权限：目录进程会签发库中已审核的记录。分别安全备份密钥与数据库（使用 SQLite 在线备份或停写后备份）；丢库后不要将旧码重新分配。新 shell 重新激活环境、设置 `STATE` 和 `tfd`，不要重新生成现有密钥。

## 登记、审核与下线

由目录运营者通过本地 CLI 操作。先核实申请者对域名的控制权、社区 HTTPS 端点以及社区运营者通过另一可信渠道公布的公钥指纹。以下示例替换为实际域名；不要把目录公钥当成社区公钥。

```sh
curl --fail --silent --show-error https://fish.example/get_rsa_pub -o "$STATE/community-public.pem"
sha256sum "$STATE/community-public.pem"  # 与社区提供的指纹核对，一致后再继续
CODE=$(tfd register --name '北海' --base-url https://fish.example \
  --public-key-file "$STATE/community-public.pem" \
  --icon https://fish.example/icon.png --api-min-version 5 --listed)
printf '%s\n' "$CODE"
tfd approve "$CODE"
tfd serve --key "$STATE/current.pem" --host 127.0.0.1 --port 7788
```

- `register` 创建待审核记录，只输出 10 位随机码（SQLite 主键冲突最多尝试 16 次，包括已下线码）。省略 `--listed` 默认不出现在公开列表，省略 `--icon` 默认空，API 默认 5。审核前无法解析。
- 在另一个已配置的 shell 中使用 `tfd update "$CODE" --base-url https://new.example --no-listed`；也可传 `--name`、`--public-key-file`、`--api-min-version`、`--icon ''`（清空）、`--listed`。修改保留码，但会退回待审核；核实后再次 `tfd approve "$CODE"`。
- `tfd offline "$CODE"` 同时停止新解析和列出，码保留；`approve` 可重新上线。下线不会禁用已保存的直连地址，也不能远程撤回已签发的记录。

`serve` 使用 Waitress，默认只监听 `127.0.0.1:7788`。生产环境通过反向代理在专用域名提供 HTTPS，原样转发 `/directory/`，不要缓存或重定向。只开放 GET；限制请求速率、最小化含码和 IP 的访问日志，过滤上游 Cookie/Authorization。若有跨源 Web 客户端，在代理上仅对受信应用来源允许无凭据 CORS。保持双方系统时间同步。联调可用 `curl -fsS "http://127.0.0.1:7788/directory/resolve/$CODE"` 以及 `curl -fsS http://127.0.0.1:7788/directory/list`；查看 JSON 不代替验签。

## 客户端构建与轮换

通过可信渠道向构建者提供目录公钥，**不要**在客户端运行时从目录下载信任锚。构建者只需两个公开参数：

```sh
# 在目录机重新导出公钥：
DIR_KEY=$(tfd public-key --key "$STATE/current.pem")
# 在构建机将 DIR_KEY 设为上述输出，然后从仓库根目录执行：
cd client
flutter pub get
flutter build apk --release \
  --dart-define=TOUCHFISH_DIRECTORY_URL=https://directory.example \
  --dart-define="TOUCHFISH_DIRECTORY_KEYS=$DIR_KEY"
```

`TOUCHFISH_DIRECTORY_URL` 是无路径、无尾斜杠的 HTTPS origin，不含 `/directory`。`TOUCHFISH_DIRECTORY_KEYS` 是原始 32 字节 Ed25519 公钥的标准有填充 Base64，多把用英文逗号连接，无空格和空项。未配置或配置错误时仅按码发现失败；不为直连引入前置检查。

1. 用 `NEXT_KEY=$(tfd keygen --key "$STATE/next.pem")` 另建新目录密钥。旧服务仍用 `current.pem`。
2. 先发布重叠信任的客户端：上面的第二个参数改为 `--dart-define="TOUCHFISH_DIRECTORY_KEYS=$DIR_KEY,$NEXT_KEY"`。确认覆盖率并用新旧签名分别测试。
3. 将服务重启为 `tfd serve --key "$STATE/next.pem"`；每份记录只有一个签名。旧版仅信任旧钥的客户端将不能按码解析，直连仍可用。过渡后发布仅信任新钥的版本并安全退役旧钥。泄露时不要保留受损钥的重叠期，应立即换钥并更新客户端信任集。**目录换钥不更改社区 RSA 绑定**；社区地址或密钥变化必须交由用户确认。

## 可选列表策略与验证

如需由本地策略（例如授权模块）限制列出，在自定义 WSGI 入口调用 `directory_service.create_app(db_path, signing_key, listing_allowed=policy)`；`signing_key` 为 Ed25519 私钥对象。`policy(record: dict) -> bool` 在每个已审核且主动列出的候选上调用，入参仅有 `code,name,icon,base_url,public_key,api_min_version`，只接受 `True`，异常使整页返回 503。使用快速本地判断，不在回调中请求社区或写数据库；它不参与按码解析和直连。内置 CLI 无附加策略，默认仍要求逐条审核并主动列出。

仓库根目录运行 `python -m pytest tests/test_directory.py`（另需 pytest），`client/` 中运行 `flutter test test/directory_resolver_test.dart`，两端共用同一个[测试向量](api/directory-v1.json)。
