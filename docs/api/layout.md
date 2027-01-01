# 客户端布局协议 Layout v1

布局配置保存在实例 `res/<port_api>/config.json` 的 `layout` 字段中，并附带
`layout_version`（默认 `1`）、`layout_updated_by`、`layout_updated_at` 元数据；
草稿保存在 `layout_draft`（仅 `root` 可读）。布局与主题（`/client/theme`）是两个独立资源，
各自维护版本与 ETag，互不失效。

> 区块、槽位、变体、参数 schema、最小尺寸、默认可见性等清单的唯一来源是
> [`layout-blocks.json`](./layout-blocks.json)。服务端校验、Flask 站长编辑器和客户端测试
> 都以该文件为准；服务端还会通过 `GET /client/layout/blocks` 对外提供同一份清单。

## 顶层结构

```json
{
  "schema": 1,
  "shell": { "...": "见下" },
  "background": { "...": "见下" },
  "styles": [ "..." ],
  "pages": {
    "chat": { "compact": null, "medium": null, "expanded": null },
    "chat_detail": { "compact": null, "medium": null, "expanded": null },
    "announcement": { "compact": null, "medium": null, "expanded": null },
    "forum": { "compact": null, "medium": null, "expanded": null },
    "account": { "compact": null, "medium": null, "expanded": null },
    "admin": { "compact": null, "medium": null, "expanded": null }
  }
}
```

* `schema`：协议结构版本，当前仅支持 `1`；写入时高于或低于 `1` 都会被拒绝。
  读取侧会保留合法的 `schema` 数值，便于客户端识别“服务端已升级”。
* `pages.<page>.<size>` 为 `null` 表示使用客户端内置默认布局。
  非 `null` 时必须包含 `slots`，并按清单放置必需的槽位与区块。
* `medium: null` 的回落：`forum` / `admin` 回落到 `expanded`，其余页面回落到 `compact`。
* `pages.admin.compact` 为预留字段，当前只接受 `null`。
* 任何部分缺失、损坏或非法时，读取侧逐字段回落默认值，不返回 5xx；客户端必须能在 `{}` 下正常启动。

## `shell`

| 字段 | 取值 | 说明 |
| --- | --- | --- |
| `home` | `chat` / `announcement` / `forum` / `account` | 默认 `chat`；**禁止 `admin`**；目标功能被关闭时由客户端回落 `chat` |
| `nav.order` | 5 个分支名的排列 | 只改变导航显示顺序，不改变 `StatefulShellRoute` 固定分支顺序 |
| `nav.hidden` | 分支名子集，去重 | 只能额外隐藏，不能覆盖服务端特性开关 |
| `nav.compact_style` | `bar` | 预留 `floating_bar` |
| `nav.label_mode` | `always` / `selected` / `never` | |
| `nav.expanded_style` | `rail` / `drawer` | |
| `app_bar.mode` | `pinned` / `floating` / `static` / `hidden` | |
| `app_bar.height` | `compact` / `normal` / `tall` | |
| `app_bar.opacity` | 整数 `20 ~ 100` | |
| `app_bar.blur` | 整数 `0 ~ 36` | |
| `app_bar.border` | 布尔 | |
| `app_bar.items` / `app_bar.hidden_items` | `brand` / `title` / `search` / `account` 的子集 | |

## `background`

```json
{ "image_url": "", "fit": "cover", "dim": 14, "blur": 0, "scale": 100 }
```

`image_url` 走外链图片规则（见下）；`fit` 取 `cover` / `contain` / `repeat`；
`dim` 为 `0 ~ 100`，`blur` 为 `0 ~ 36`，`scale` 为 `10 ~ 400`。
优先级固定为“用户本地背景 > 服务端默认背景”。

## `styles`

最多 16 套；`id` 匹配 `[a-z0-9_-]{1,48}` 且不可重复。

| 字段 | 取值 |
| --- | --- |
| `id` / `name` | `id` 必填且唯一；`name` ≤ 40 字 |
| `bg` / `accent` | `#RRGGBB`，默认 `#FFFFFF` / `#000000` |
| `opacity` | 整数 `10 ~ 100`，默认 `100` |
| `blur` | 整数 `0 ~ 36`，默认 `0` |
| `radius` | `null`（跟随 theme）或整数 `0 ~ 40` |
| `border` | `null` 或 `{color: #RRGGBB, width: 0~4, opacity: 0~100}` |
| `shadow` | `none` / `soft` / `lifted` |
| `frame` | `null` 或 `{image_url, slice: 1~64, width: 0~64, fill: bool}` |

`frame.image_url` 必须是非空位图 URL（拒绝 `.svg` 路径）。Flutter 的 `centerSlice` 只支持位图拉伸，
九宫格 `borderRepeat` 的 `round` / `repeat` 会退化为 `stretch`。服务端预置了
`/res/frames/gilded.png`、`vermilion.png`、`tech-bracket.png`（1x）及对应 `@2x` / `@3x`。
不提供 `customCss` / `custom_css` / `globalCustomCss` 等逃生口，出现即拒绝。

## 页面、槽位与区块

清单中每个页面声明 `sizes`、`medium_fallback`、`slots`；每个槽位声明可用尺寸、允许的区块类型与
必需区块（`required`）。

```json
"pages": {
  "forum": {
    "expanded": {
      "slots": {
        "header": [ { "id": "f-mast", "type": "masthead", "span": 12 } ],
        "main": [
          { "id": "f-feed", "type": "topic_stream", "span": 8, "variant": "editorial" }
        ],
        "aside": [ { "id": "f-boards", "type": "board_directory", "span": 12 } ]
      }
    }
  }
}
```

槽位可写成区块数组（等价 `mode: "grid"`）或对象：

```json
{ "mode": "free", "design_width": 1280, "blocks": [ ... ] }
```

### 区块通用字段

| 字段 | 说明 |
| --- | --- |
| `id` | 必填，页面+尺寸内唯一，`[a-z0-9_-]{1,48}` |
| `type` | 必须是清单中存在且该槽位允许的区块类型 |
| `span` | 网格 `1 ~ 12`；`compact` 下自动规范化为 `12` |
| `variant` | 必须是该区块 `variants` 之一；无变体时为空字符串；非法值写入拒绝、读取回落到第一个 |
| `style` | 引用 `styles[].id` 或空字符串；写入时引用不存在的 id 会被拒绝 |
| `accent` / `bg` | `#RRGGBB` 或空字符串 |
| `opacity` | `null` 或整数 `10 ~ 100` |
| `blur` | `null` 或整数 `0 ~ 36` |
| `borderless` | 布尔，默认 `false` |
| `visible_to` | `all` / `member` / `admin` / `root`，默认取清单的 `default_visible_to`（`pending_boards` 默认 `admin`） |
| `title` | 覆盖标题，≤ 60 字，空值用客户端本地化默认文案 |
| `params` | 按区块类型的参数 schema 校验，未知键拒绝、缺失键补默认值 |
| `overlap` | 仅 `free` 模式允许为 `true`，且仅 `masthead` / `custom_note` 可设为 `true` |

### 必需区块

以下区块缺失时写入拒绝、读取时回落到内置默认布局：

| 页面 | 必需区块 |
| --- | --- |
| `chat` | `list.conversation_list` |
| `chat_detail` | `top.chat_header`、`main.message_panel` |
| `announcement` | `main.announcement_feed` |
| `forum` | `main.topic_stream` |
| `account` | `header.profile_card`、`main.settings_entries` |

`settings_entries` 的安全入口 `change_password` / `session_devices`
（见清单 `blocks.settings_entries.locked_entries`）不可出现在 `params.hidden` 中。

### 自由画布 `free`

自由画布区块在通用字段外必须带坐标：`x`、`y`、`w`、`h`（`z` 默认 1，`rotate` 默认 0）。

| 字段 | 规则 |
| --- | --- |
| `x` / `w` | 槽位宽度百分比，`0 ≤ x ≤ 100`、`0 < w ≤ 100`、`x + w ≤ 100` |
| `y` / `h` | 设计稿逻辑像素（基于 `design_width`），`y ≥ 0`、`h > 0`、`y + h ≤ 6000` |
| `z` | 整数 `1 ~ 999` |
| `rotate` | 数值 `-180 ~ 180` |
| `design_width` | 缺省按尺寸取 `390 / 768 / 1280`，合法范围 `200 ~ 4096` |

* 每种区块有最小尺寸（清单 `min_size`）：`w` 换算为像素 `design_width * w / 100` 后不得低于最小宽度，
  `h` 不得低于最小高度。
* `message_panel` 在 `compact` 下宽度必须为 `100`，自由画布最小 `320 × 360`。
* 自由画布下区块高度固定，内容在区块内部滚动。

## 限制与校验

| 项 | 上限 |
| --- | --- |
| 整个 layout JSON（规范化后紧凑编码） | 256 KB |
| 每页每尺寸区块数 | 24 |
| 自由画布高度（`y + h` 最大值） | 6000 设计像素 |
| `styles` | 16 |
| `custom_note.body` | 2000 字 |
| `title` | 60 字 |
| URL | ≤ 512 字符；规则同 `isValidThemeUrl`（允许 `/` 站内路径与 `http`/`https`，拒绝 `user@host`、`..`、`//host`、控制字符与其它协议） |

外链图片规则（画框 `frame.image_url`、背景 `background.image_url`）：

* 客户端加载限 5 MB、10 秒超时，按文件头校验 PNG / JPEG / WebP / GIF，不信 `Content-Type`；
* 不携带 Cookie / JWT，不跟随跨域重定向到内网地址，按 URL 缓存；
* 加载失败时画框退回普通边框、背景退回纯色；
* 外链图片会让第三方图床看到成员 IP，站长编辑器应对外链输入框提示。

写入校验规则（`validate_layout`）：

* 非法字段、未知区块、未知页面/尺寸/槽位、越界坐标、低于最小尺寸、缺失必需区块都会被拒绝，
  返回字段路径级错误，例如 `pages.chat.expanded.slots.list[0].type`、`shell.home`、`pages.forum.expanded.slots.main`。
* 出现 `customCss` / `custom_css` / `globalCustomCss` 一律拒绝。
* 读取校验（`normalize_layout`）逐字段宽容清洗，未知字段/未知区块跳过，缺失必需区块时该页尺寸回落 `null`，
  绝不抛出异常或返回 5xx。

## API

### `GET /client/layout`

公开只读，无需鉴权，不参与请求加密。返回：

```json
{ "schema": 1, "version": 7, "layout": { "schema": 1, "shell": {}, "background": {}, "styles": [], "pages": {} } }
```

响应头包含 `ETag`、`Cache-Control: no-cache`、`Access-Control-Expose-Headers: ETag`。
支持 `If-None-Match`（`*`、弱校验 `W/`、多值列表），内容未变化时返回 `304 Not Modified`
（空响应体，仍带 `ETag` 与 `Cache-Control`）。布局服务端规范化结果与响应体/ETag 按原始对象身份与版本缓存，
避免每次请求重复扫描。

读取 `config.json` 失败（包括损坏 JSON）时回落默认布局并返回 `200`，不返回 5xx。

### `GET /client/layout/blocks`

返回 `docs/api/layout-blocks.json` 的内容（同样的 ETag / 304 协商），供 Flask 编辑器与调试使用。

### `GET /res/frames/<filename>`

托管 `res/frames/` 下的九宫格 PNG 位图，仅允许该目录下的 `.png` 文件名，其他路径返回 `404`。

### `POST /auth/server_settings/update`

仅 `root` 可用，与既有服务器设置共用端点。新增键：

* `layout`：完整或部分布局配置，按以下语义合并后原子写入：
  * `shell`、`background`：按对象递归深合并；字段传 `null` 恢复该字段默认值；整个 `shell` / `background` 传 `null` 恢复默认段。
  * `styles`：传入的数组决定最终成员与顺序；已存在的同 `id` 样式按对象字段深合并（可只提交改动字段），
    被省略的 `id` 视为删除；传 `null` 清空为 `[]`。
  * `pages`：`pages.<page>.<size>` **整份替换**（不与当前值深合并）；传 `null` 恢复该尺寸默认值（`null`），
    `pages.<page>: null` 恢复该页全部尺寸的默认值。区块顺序与删除以提交内容为准。
  * 顶层 `layout` 传 `null` 恢复整个默认布局。
  * 校验通过后 `layout_version += 1`，记录 `layout_updated_by` 与 `layout_updated_at`。
* `layout_draft`：仅 `root` 可读写的草稿，校验与合并规则同 `layout`，但不改变 `layout_version`，
  也不会出现在公开的 `GET /client/layout` 中；传 `null` 清除草稿。草稿通过
  `/auth/server_settings/query`（root）返回的 `layout_draft` 读取，供客户端管理员预览。

失败返回：

```json
{"success": false, "error": "VALIDATION_INVALID_REQUEST", "field": "layout.pages.chat.expanded.slots.list[0].type"}
```

权限不足返回 `PERMISSION_DENIED`（403）；原子写入失败返回 `RESOURCE_UNAVAILABLE`（503），
版本号与已保存内容保持不变。

`/auth/server_settings/query` 与更新接口的返回值包含 `layout`、`layout_version`、
`layout_updated_by`、`layout_updated_at`、`layout_draft`；公开的 `/info` 不下发布局数据。

## 草稿与预览约定

* 只有 `root` 可以写入与读取 `layout_draft`。
* 客户端（管理员开关）拉取草稿后仅本地预览，在角落标出是否触发兼容检测及原因；
  发布时由站长把草稿提交为 `layout`（递增 `layout_version`），或清除草稿。
* Flask 编辑器可先写 `layout_draft` 再在真机确认，确认后再发布。

## 客户端实现对应（P1/P2 计划）

* `client/lib/models/layout_config.dart`：逐字段宽容解析、缺失必需区块补回、`schema` 不兼容标识。
* `client/lib/services/layout_config_service.dart`：按社区 `instance_fingerprint` 隔离缓存、ETag 协商。
* `client/lib/services/layout_image_loader.dart`：外链图片安全加载（5 MB / 10 秒 / 文件头校验 / 不携带认证）。
* `client/lib/theme/layout_style_mapper.dart`：结构化样式映射到 `BoxDecoration` / `BackdropFilter` / `DecorationImage(centerSlice)`，
  不覆写 `textTheme` / `primaryTextTheme`，不写死不透明 `Scaffold.backgroundColor`。
* `client/lib/widgets/layout/`：`block_registry.dart`、`slot_renderer.dart`、`page_layout_renderer.dart` 及通用区块；
  `layout_blocks_sync_test.dart` 校验客户端注册表与 `docs/api/layout-blocks.json` 一致。
