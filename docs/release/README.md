# TouchFish V5 内部交付与发布检查

**当前结论：禁止外发。** 本库根目录没有覆盖服务端整体的许可文件；[服务端说明](../../README.md)也没有授予此类权利。[jwks_client.py](../../jwks_client.py) 的 MIT 标注仅是该文件的线索，不能推及整个服务端；[客户端许可证](../../client/LICENSE)也不是服务端授权。未收到权利人依据、未完成下述审查前，不对外分发、销售、上线托管或声称具备闭源授权。内部包只供已有合法权限的人员复核。

- 版本与范围：[VERSION](VERSION) · [CHANGELOG](../../CHANGELOG.md)
- 运营方：[ICP、内容治理、安全与留存](operations.md)
- 商务与法务：[版本权益、报价模型和许可核验](commercial.md) · [订单、合同、数据处理及支持附件](contracts.md)
- 实施方：[接口](../api/main.md) · [主题](../api/theme.md) · [密钥](../jwt_keys.md) · [代理](../performance_and_proxy.md) · [客户端](../../client/README.md)

## 1. 选定版本与基线

[VERSION](VERSION) 是本仓库**服务端及集成源码包**的版本源，单行，无 `v`。项目采用语义化版本：不兼容 API、数据或部署契约变更升主版本，向后兼容功能升次版本，兼容修复升补丁；预发布只用 `-alpha.N`、`-beta.N`、`-rc.N`（非负整数且无多余前导零）。发布过的版本不得原地替换。`dev-build` 不是正式版号。变更应更新 [CHANGELOG](../../CHANGELOG.md) 首个二级标题 `## [版本]`，正文含反引号包围的客户端完整版本、变更日期、修改说明、迁移、已知风险及回退步骤。

客户端沿用 [pubspec.yaml](../../client/pubspec.yaml) 的独立 `x.y.z+构建号`。本包不出客户端二进制，不冒用上游构建号发包；将来发版时由客户端负责人核对更新通道，递增版号和构建号，同步变更记录与修改日期。所有验收都绑定同一个完整 Git 提交。不要把待合入的分支当作已交付功能。

## 2. 本地复现（不触发 CI）

在**受信任的完整本地仓库根目录**使用 Git、Python 3.10+ 标准库，无需网络或业务密钥。以下为 POSIX 示例，`python` 指所选解释器。先审阅所有已跟踪文件、未跟踪但必需的源码及脚本，确认没有真实数据或密钥。不要在输出目录放任何其他资料。

```sh
git status --short
git rev-parse HEAD
python tools/release_bundle.py preflight
```

`preflight` 检查已跟踪改动、文件策略、必要材料、版本一致性和根目录 `LICENSE`、`LICENSE.md`、`COPYING` 之一非空；缺失则以非零状态报告 `BLOCKED`。**这时停止发布**。文件存在也只说明通过机械检查，不代表许可覆盖、测试通过或已批准。

仅做内部复核时，可在独立目录生成两份源码快照；这不是解除发布阻断的方式。工具拒绝覆盖已有文件；重复演练需换新目录。

```sh
set -eu
umask 077
v=$(cat docs/release/VERSION)
z="touchfish-${v}-internal.zip"
python tools/release_bundle.py build --output dist/review-a
python tools/release_bundle.py build --output dist/review-b
cmp "dist/review-a/$z" "dist/review-b/$z"
(cd dist/review-a && sha256sum -c "$z.sha256")
python tools/release_bundle.py verify "dist/review-a/$z"
```

- 交接对象：ZIP 和同目录同名 `.zip.sha256`。`build` 回读自验，`verify` 离线运行且不解压。包顶层只有同名目录，内有 `MANIFEST.json`（集成版本、客户端版本、完整提交、`internal_only` 和除自身外每个文件的 SHA-256）。含服务端、客户端及平台工程、网关、依赖清单、构建脚本、测试、许可证资料和文档；不是安装包、数据库备份或离线依赖仓库。
- 打包从同一 `HEAD` 的 Git blob 读取，固定路径顺序、时间戳、文件模式、无压缩 ZIP，保留原始字节。已暂存或未暂存的跟踪改动会阻断；未跟踪及未提交的忽略文件一律不入包。源码与成包各限 64 MiB。拒绝链接、子模块、不安全路径、未审文件类型、运行目录 `res/`（不含 Android 资源）、常见私钥标记和未解析的 LFS 指针。新增合法输入应先评审策略并补测试，不能改名蒙混。检查不能发现所有硬编码秘密、个人信息或素材权利问题；须人工复核，包括测试、文档、工作流与图片元数据。若发现泄密先隔离、撤销并轮换，再清理和重验。
- 接收人用**独立可信**的工具副本，核对另一路径获取的审批记录、提交和摘要。不能执行待验包里的程序来证明它自己可信。把 `ZIP` 指向收到的原名文件，`EXPECTED_SHA256` 设为独立获得的小写摘要，运行 `python tools/release_bundle.py verify "$ZIP" --sha256 "${EXPECTED_SHA256:?缺少可信摘要}"`。它校验旁文件、CRC、条目模式、路径、清单覆盖和重编码结果。签名与来源认证不在工具范围内；攻击者能一起替换包和旁文件，单独的校验和不足以证明来源。
- 校验失败即隔离整对文件并联系制包人重新生成，不修改清单或重写旁文件。成功后才在空的隔离目录解包，禁止自动运行内含工作流。用批准的依赖镜像/缓存复建；Python 清单有范围依赖，须另存解释器、平台和实际解析清单。字节可复现只指源码包，不保证平台二进制可复现。

### 核心链路回归与降级演练

在隔离的测试环境中用仓库声明的依赖、pytest、Flutter 3.38.7 运行，使用临时数据库、回环端口和模拟提供商。不要配置真实云账号。可选 SDK 的离线适配测试另装 `requirements-moderation.txt`；不要将跳过记为通过。

```sh
python -m pytest -q tests/test_release_gates.py tests/test_release_bundle.py \
  tests/test_admin_analysis.py tests/test_moderation.py tests/test_moderation_sdks.py \
  tests/test_community_license.py tests/test_directory.py
export TF_TEST_PYTHON="$(python -c 'import sys; print(sys.executable)')"
export NO_PROXY=localhost,127.0.0.1,::1 no_proxy=localhost,127.0.0.1,::1
cd client
PUB_HOSTED_URL=https://pub.flutter-io.cn flutter pub get --enforce-lockfile
flutter test --no-pub test/community_selector_test.dart test/community_switch_test.dart \
  test/directory_resolver_test.dart test/request_challenge_api_test.dart
```

- `/info` 与 `/client/theme` 的公开字段按层对照独立清单。建群策略为 `admin_only` 时，普通用户建群、管理邀请码、修改设置、查询摘要和健康指标、查看与处置举报、导出审计均须返回 403。
- 并发演练使用 12 个并行客户端，以同一账号向同一群各发 4 条不同消息，每条用同一客户端 ID 重试一次。要求重试返回原 ID，落库序号连续，推送回调与唯一消息一一对应。这是进程内功能演练，不是线上吞吐量承诺。
- 模拟目录超时，确认当前社区不变、可手动直连；再用两个回环服务验证登录、切换和恢复。让模拟 AI 请求挂起后返回 503，验证故障前、中、后群消息均可存储和推送，摘要失败不影响健康统计。阻塞模拟审核，确认 HTTP 和实时消息仍投递，超时进入人工队列。
- 上述演练不能替代全量回归、真实网络压测、外部服务验收或设备测试。升级前单独核对[目录](../directory.md)、[问答](../api/challenges.md)、[模型与健康指标](../api/analysis.md)、[举报与审核](../api/reports.md)及[离线授权](../community_license.md)配置。

## 3. 发布前检查表（逐行附证据，空项视为阻断）

| 负责人 | 必须完成 | 留档 / 否决条件 |
|---|---|---|
| 版本负责人 | 候选提交冻结、依赖和源码差异复核、审阅修改声明、两次打包比对、独立验证 | 提交、版本、SHA-256、工具链、验证输出；缺文件或混入私密数据即停止 |
| 权利人与法务 | 服务端完整权属及拟用场景书面依据；客户端 AGPL 对应源码可得性、声明、CLA 状态；字体、图标、第三方依赖逐项确认 | [许可台账](commercial.md)与实际获取测试；任何授权范围不明即停止 |
| 测试负责人 | 隔离环境运行 `python -m pytest tests`（需 pytest 和服务端依赖），客户端在 `client/` 运行 `flutter pub get`、`flutter analyze`、`flutter test`；核实各目标平台安装、升级、卸载与 UI | 记录版本、实测矩阵与失败/跳过原因；不能用制包测试替代产品回归 |
| 集成负责人 | 验证邀请码并发与限流、主题回退、目录上下架、多服凭据和缓存隔离、问答入群、AI 禁用与超时、举报复核、报表脱敏及分版降级 | 记录操作账号角色、目标实例、预期与实测；未实现功能剔除并重签范围或阻断 |
| 运营、安全、隐私 | 完成[运营检查](operations.md)；核实地区、主体、业务、披露入口、MFA、轮换、审计、恢复和删除演练 | 脱敏回执、演练记录和紧急联络人；不具备前置条件不开通 |
| 商务与交付 | 填妥[合同及附件](contracts.md)，确认服务界面、第三方额度、退出方式、值班与复核人 | 仅有权人员可审批和签署。无授权不得发布、签名、打标签、上传或触发流水线 |

## 4. 升级演练与回退

1. 先在隔离副本冻结写入，记录旧提交、版本、实例编号、域名、配置差异、数据库迁移点与对象版本。分别加密备份 `server_config.json`、`res/<API端口>/`、外置数据库和对象存储；密钥受控单独保管。恢复副本并验证记录数、附件抽样及授权后方可继续。
2. 在新目录使用相同依赖和脱敏副本，阻断真实邮件、目录广播和外部模型。新建隔离实例可用 `python main.py --create-new-config --bind 127.0.0.1`；已有副本按实际编号执行 `python main.py --use-config <编号> --bind 127.0.0.1 --start-api`。核对 `/info`、`/client/theme`、登录、消息收发和附件，检查没有意外对外连接；再按批准流量逐实例灰度。首批观察窗口、登录/错误率与延迟阈值由双方事前填入变更单。
3. 鉴权异常、跨服串数据、内容流出、迁移错误或超阈值时立即暂停扩量、停止外发并保留最小证据。隔离写入，切回已验证旧版；如数据不兼容同步恢复同一时间点的库、对象和配置，核对切换后新增写入、对账及补录方案，避免盲目覆盖。泄露的密钥不得随备份重新启用。回归通过、责任人复核后再恢复访问。

**验收记录（复制填报，不放源码包）**：版本与提交____；复核日期/人____；压缩包摘要及独立来源____；覆盖平台、测试和缺口____；授权/备案/合同证据编号____；恢复点、实际耗时及丢失窗口____；阻断项及整改负责人____；结论（阻断/进入人工审批）____。
