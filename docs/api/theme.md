# 主题与欢迎页 API（M2 / TF-029 ~ TF-038）

主题配置保存在实例 `res/<port_api>/config.json` 的 `theme` 字段中，并附带
`theme_version`（默认 `1`）、`theme_updated_by`、`theme_updated_at` 元数据。

## 结构

```json
{
  "brand": {"app_name": "", "logo_url": ""},
  "welcome": {
    "layout": "hero",
    "title": "",
    "subtitle": "",
    "description": "",
    "button_text": "",
    "background_image_url": ""
  },
  "colors": {
    "primary": "#6750A4",
    "secondary": "#625B71",
    "tertiary": "#7D5260",
    "dark_primary": "#D0BCFF",
    "dark_secondary": "#CCC2DC",
    "dark_tertiary": "#EFB8C8"
  },
  "shape": {"corner_radius": 20},
  "typography": {"font_family": ""},
  "motion": {"mode": "full", "lottie": null}
}
```

* `welcome.layout`：`hero` / `split` / `minimal`。
* `motion.mode`：`full` / `reduce`；`lottie` 为内嵌 Lottie JSON 对象或 `null`。
* 文案字段留空表示使用客户端内置本地化文案。

## GET /client/theme

公开只读接口，无需鉴权，不参与请求加密。

返回：

```json
{"version": 2, "theme": { ... }}
```

响应头包含 `ETag` 与 `Cache-Control: no-cache`（可缓存但每次必须带 `If-None-Match` 回源协商，保存后立即可见）。
请求携带 `If-None-Match`（支持 `*`、弱校验 `W/` 与多值列表）且内容未变化时返回
`304 Not Modified`（响应体为空，仍带 `ETag` 与 `Cache-Control`）。

读取侧对损坏/被篡改的 `config.json` 做字段级清洗，非法字段回落默认值，不返回 5xx。

## POST /auth/server_settings/update

仅 `root` 可用，与既有服务器设置共用端点。请求体可带 `theme` 对象做部分更新
（按 section/字段深合并，缺失字段保留当前值并补默认值）：

```json
{
  "uid": 1,
  "password": "...",
  "detail_error": true,
  "theme": {
    "welcome": {"layout": "split", "title": "欢迎来到摸鱼社区"},
    "colors": {"primary": "#1565C0"},
    "shape": {"corner_radius": 16}
  }
}
```

* 校验失败返回 `400 VALIDATION_INVALID_REQUEST`，并附带出错字段路径：
  ```json
  {"success": false, "error": "VALIDATION_INVALID_REQUEST", "field": "theme.colors.primary"}
  ```
* 校验通过后 `theme_version += 1`，记录 `theme_updated_by`（操作者 uid）与
  `theme_updated_at`；原子写入失败时版本号不变。
* 返回值（`include_manage` 视图）包含 `theme`、`theme_version`、
  `theme_updated_by`、`theme_updated_at`。

`/auth/server_settings/query` 同样返回上述管理字段；公开的 `/info` 不下发 `theme`
（避免把 Lottie 等大字段带进高频轮询）。

[离线授权](../community_license.md)只控制快捷预设入口（`license.features.theme_presets`），不改变以上读写规则。授权到期时已保存的颜色、圆角、文案等不重置，root 仍可手工调整、保存。

## 校验规则（TF-031）

| 字段 | 规则 |
| --- | --- |
| `colors.*` | `#RRGGBB` |
| `shape.corner_radius` | 整数，`0 ~ 40` |
| `brand.app_name` | 字符串，≤ 40 字符 |
| `welcome.title` | ≤ 80 字符 |
| `welcome.subtitle` | ≤ 160 字符 |
| `welcome.description` | ≤ 600 字符（允许换行/制表符；`\r\n`、`\r` 会先归一化为 `\n`） |
| `welcome.button_text` | ≤ 32 字符 |
| `typography.font_family` | ≤ 64 字符 |
| `brand.logo_url` / `welcome.background_image_url` | ≤ 512 字符；仅 `http`/`https` 或同源 `/` 相对路径，拒绝 `javascript:`、`data:`、`ftp:`、`//host`、目录穿越、URL 中携带 `user:pass@` 凭据 |
| `motion.lottie` | 结构合法（`v/fr/ip/op/w/h/layers`）、`op > ip`、`fr/w/h > 0`、`layers` 为非空对象数组；紧凑 JSON ≤ 512KB；禁止任何外部资源引用（`u` 非空、含协议的字符串；图片资源 `p` 只允许非空的内嵌位图 `data:image/(png|jpeg|webp|gif);base64,…`，裸文件名/路径/SVG/空 data URI 一律拒绝） |

未知字段会以出错字段路径被拒绝，不会静默丢弃。

## 客户端实现对应（TF-033 ~ TF-038）

* `client/lib/models/theme_config.dart`：主题模型、字段级容错解析、Lottie 校验、6 套预设。
* `client/lib/services/theme_config_service.dart`：缓存优先启动、ETag 协商、并发刷新防旧响应覆盖；以服务端 200 响应为准（服务端重置/回滚版本后也能生效），切换服务器时清空主题缓存并重新拉取；配置删除/断网/非法值回落内置主题。
* `client/lib/theme/theme_mapper.dart`：服务端色值 → 亮/暗 `ColorScheme`（可读前景对比度 ≥ 4.5）、圆角/字体 → `ThemeData`。
* `client/lib/widgets/welcome_view.dart`：`hero`/`split`/`minimal` 三种布局、背景图占位、Lottie 动效与静态回退。
* `client/lib/screens/theme_editor_screen.dart`：管理页主题编辑器（预设、配色、圆角、文案、背景图/Lottie 上传、实时预览、字段级报错）。
