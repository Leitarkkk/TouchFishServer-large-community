# TouchFish V5 API 文档（信息相关部分）

**请确保在阅读本文档前阅读了[主文档](main.md)。**

- `* GET /info` 查询服务器信息

请求体：无

返回体；

```
{
    "captcha" : <is_captcha>,
    "captcha_provider" : <captcha_provider>,
    "captcha_site_key" : <captcha_site_key>,
    "default_asset_urls" : {
        "logo" : "/avatar/get_logo",
        "forum" : "/avatar/get_default/forum",
        "user" : "/avatar/get_default/user",
        "group" : "/avatar/get_default/group"
    },
    "email_activate" : <is_email_activate>,
    "external_login_issuers" : [<iss>, ...],
    "external_auth_url" : "https://auth.example.touchfish.xin",
    "external_auth_providers" : [{"id": "github", "name": "GitHub"}],
    "allow_register" : <true_or_false>,
    "registration_mode" : "open" | "invite",
    "license" : {
        "version": "V5",
        "issuer": null,
        "edition": "Community",
        "features": {"ai_summary": false, "directory_listing": false, "theme_presets": false}
    },
    "community" : {
        "mode" : "multi" | "single",
        "group_create_policy" : "everyone" | "admin_only" | "disabled",
        "groups_limit" : <groups_limit>
    },
    "platform_auth_enabled" : <true_or_false>,
    "jwt_signing_algorithm" : <jwt_signing_algorithm>,
    "jwt_issuer" : <jwt_issuer>,
    "jwt_jwks_uri" : <jwt_jwks_uri>,
    "jwt_jwks_enabled" : <true_or_false>,
    "file_last_time" : <file_last_time>,
    "groups_limit" : <groups_limit>,
    "max_file_size" : <max_file_size>,
    "max_avatar_size" : <max_avatar_size>,
    "user_storage_quota" : <user_storage_quota>,
    "max_message_length" : <max_message_length>,
    "max_request_message_length" : <max_request_message_length>,
    "min_search_length" : <min_search_length>,
    "features" : {
        "chat" : {
            "private_chat" : <true_or_false>,
            "group_chat" : <true_or_false>,
            "group_create" : <true_or_false>,
            "friend_request" : <true_or_false>,
            "read_receipt" : <true_or_false>
        },
        "forum" : <true_or_false>,
        "sticker" : <true_or_false>,
        "announcement" : <true_or_false>,
        "presence" : <true_or_false>
    },
    "min_group_name_length" : <min_group_name_length>,
    "max_group_name_length" : <max_group_name_length>,
    "port_api" : <port_api>,
     "port_tcp" : <port_tcp>,
     "ice_servers" : [
         {"urls": ["stun:stun.epygi.com", "stun:stun.fitauto.ru"]}
     ],
     "server_name" : <servername>,
    "single_group_max_people" : <single_group_max_people>
}
```

Example:

```
{"captcha":false,"captcha_provider":"image","captcha_site_key":"","default_asset_urls":{"logo":"/avatar/get_logo","forum":"/avatar/get_default/forum","user":"/avatar/get_default/user","group":"/avatar/get_default/group"},"email_activate":false,"file_last_time":72,"groups_limit":30,"max_file_size":-1,"max_avatar_size":-1,"user_storage_quota":-1,"max_message_length":10000,"min_group_name_length":1,"max_group_name_length":50,"port_api":7001,"port_tcp":1145,"ice_servers":[{"urls":["stun:stun.epygi.com","stun:stun.fitauto.ru"]}],"server_name":"TouchFish","single_group_max_people":200}
```

`captcha_provider` 为验证码类型：`image` 表示内置图片验证码，其余（`turnstile` / `hcaptcha` / `recaptcha`）为第三方验证码，此时 `captcha_site_key` 供客户端渲染 `GET /auth/captcha/page` 页面使用；服务端私钥 `captcha_secret` 不会下发。详见[账号文档](auth.md)。

`ice_servers` is used by the client for WebRTC ICE negotiation. Set
`rtc.turn_enabled` to `true` and configure `rtc.ice_servers` in the instance
configuration to publish TURN servers.

`external_login_issuers` 为已配置的外部登录签发方 `iss` 列表（仅标识，不含任何密钥）；为空数组表示服务器未启用外部平台登录。详见[账号文档](auth.md)的「第三方签发（外部平台登录）」。

`external_auth_url` 为外部登录平台（TouchFish Auth）的基址，例如 `https://auth.example.touchfish.xin`；空字符串表示未配置。
**客户端的外部登录发现流程依赖该字段**：先读它，再请求 `{external_auth_url}/.well-known/auth-config` 获取登录方式清单；
为空时应隐藏「用外部平台登录」入口，而不是硬编码地址。

`external_auth_providers` 是认证平台当前可用的**第三方登录方式**（如 GitHub），由本服务代为拉取
`{external_auth_url}/api/site` 的 `oauth_providers` 后下发，**成功缓存 60 秒、失败缓存 30 秒**。


客户端应据此渲染 GitHub 登录等按钮。


`allow_register` 表示本服是否允许自助注册（默认 `true`）。为 `false` 时 `POST /auth/register` 返回 `REGISTER_DISABLED`，
外部平台也应据此拒绝新账户的开通。客户端应隐藏注册入口。

`registration_mode` 为注册模式：`open`（默认，自助注册，旧部署行为）或 `invite`（注册必须提供有效邀请码）。缺失视为 `open`。

`platform_auth_enabled` 表示是否启用平台专用端点（`/auth/platform/*`，见[账号文档](auth.md)）。
该字段只表示开关状态，不泄露白名单与令牌等安全配置。

`jwt_signing_algorithm` 为本服当前签发 access token 的算法（默认 `HS256`；配置非对称算法后为 `RS256`/`ES256` 等）。
`jwt_issuer` 为 token 的 `iss`；`jwt_jwks_uri` 为可供外部平台验签的 JWKS 地址（绝对 URL）；
`jwt_jwks_enabled` 表示 JWKS 端点是否开放；关闭时 `jwt_jwks_uri` 为空字符串。
HS256 模式下 JWKS 为空数组，属正常现象。
详见[账号文档](auth.md)的「本服作为签发方（非对称 JWT / JWKS / Discovery）」。

`license` 为[离线授权](../community_license.md)的只读摘要，管理端查询/保存也会返回。`version` 是服务器 API 主版本，`issuer` 是已验签的授权方显示名（未授权时为 `null`），`edition` 是当前有效的许可类型 `Community` 或 `Pro`。不返回签名、到期时间、指纹、密钥或完整许可证。旧服务器缺少该对象时关闭预设等增强入口，手工编辑与历史数据仍可用。`license.features` 与以下顶层开关独立，不能作为目录验签凭证。

`features` 为服务器功能开关的当前值（在实例 config.json 的 `features` 中配置，缺省全部开启）。
按设计，细分开关关闭后对应写操作会被服务端拒绝（错误码 `FEATURE_DISABLED_*`），客户端应据此隐藏入口；
各端点的检查点随版本逐步接入。
当前可开关项：`chat.private_chat`（私聊消息）、`chat.group_chat`（群消息）、`chat.group_create`（建群）、
`chat.friend_request`（好友申请）、`chat.read_receipt`（已读回执）、`forum`（论坛写操作）、`sticker`（贴纸写操作）、
`announcement`（公告写操作）、`presence`（好友在线状态）。

`max_request_message_length` 为好友/入群申请留言的最大长度（默认 200）。
`min_search_length` 为搜索关键词的最小长度（默认 2）。

`community` 描述社区形态：`mode` 为 `multi`（多群组，默认）或 `single`（单社区空间）；
`group_create_policy` 下发最终生效的建群策略 `everyone`（默认）/`admin_only`/`disabled`（`features.chat.group_create=false` 时恒为 `disabled`，`single` 模式下未禁用时恒为 `admin_only`）；`groups_limit` 同顶层字段。
老服务端没有该对象，客户端缺失时应回落到 `multi` + `everyone`。



`legal` 为合规信息（备案号等），默认全部为空字符串，服务端不预置任何备案号。字段：`icp_number`（如 `京ICP备12345678号-1`）、`icp_url`、`police_number`（如 `京公网安备11010502012345号`）、`police_url`、`company_name`、`privacy_url`、`terms_url`。URL 仅允许 `http`/`https`；root 通过 `/auth/server_settings/update` 的 `legal` 对象部分更新，空字符串表示清除，格式非法返回 `VALIDATION_INVALID_REQUEST`。客户端缺失时按空处理，空值不应占位。
