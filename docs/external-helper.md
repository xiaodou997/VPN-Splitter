# External 控制 App / Helper 开发入口

> 2026-12-26：这套 Helper、它的构建入口和界面已随 [界面 3.0](adr/ADR-EX-UI-05-three-questions-one-page.md) 移除，本页只作为当时的记录。现在的后台服务是 VPNRouteService。

EX-INT-03B/03D 已有从已保存方案、原生身份验证到受限会话/原路由事务及恢复核查的调用代码；不是已通过系统验收的日常版。旧 `external-run` 仍能使用规则管理，其 ad-hoc 身份不能注册或调用特权 Helper。本页不要求重做旧网络实验、不恢复 WG 签名。

## 已有持续试用签名版

直接按[新版操作与升级步骤](evidence/ex-ui-01-consumer-window.md#给试用者)操作即可。EX-INT-14 支持核对单个上半区 /1 和其余前缀构成的分段默认路由。界面能区分形态不可识别、保护范围、已有路由冲突和试用超限。域名在 Helper 预检时解析，IPv4 预览按钮仅展示地址与网段。

## 当前安全入口：只测试、只构建

在现有项目中以普通用户执行：

```bash
git pull --ff-only && \
/bin/bash dev.sh external-helper-test && \
/bin/bash dev.sh external-helper-build
```

测试包含新的 ExternalControl 完整包 Debug/Release 和 tests/external_helper；模拟系统服务/对话框不会注册 Helper 或修改路由。构建同时编译真实 ExternalPreview 和 VPNExternalHelper，打包为独立 VPN-Splitter-ExternalControl.app，检查 arm64、重签及严格校验，最后输出哈希。默认摘要：

```text
schema=external-helper-build-v1
compile=PASS
execution=NOT_RUN
network_settings=NOT_APPLIED
helper_installation=NOT_REQUESTED
signing=ADHOC_NOT_AUTHORIZED
configuration=debug
session_mode=FINITE_TRIAL
route_trial=DISABLED
```

默认产物仅用于编译检查，不安装或激活。构建器不会下载依赖、打开 App、执行产物、提权、修改 /Applications 或运行 launchctl。无需清缓存、锁或旧恢复标记。旧 LocalDev、前台执行器和 WG 入口保留。

## 签名联调候选（不是当前必须操作）

准备好本机可用的 Apple 代码签名身份时，构建器接受成对的 `--identity` 与 `--team-id`。两个 ID/Team 都会独立核对；不输出私钥、profile 或 VPN 配置。签名不是公证或系统批准，不能把构建 PASS 当成可发布。

Developer ID 模式要求主 App 和内嵌 Helper 均带 Apple 安全时间戳；构建后会拒绝缺失时间戳的产物。本机一份签名候选的 Apple 公证与票据验证已单独完成，见 [Helper 签名/公证证据](evidence/ex-int-03b-helper-signing-notarization.md)。默认 ad-hoc 构建没有系统服务授权能力。

```text
dev.sh external-helper-build --identity <本机签名身份> --team-id <10位团队ID>
```

这仍是禁止路由写入的候选。显式 `--route-trial` 只能和真实身份参数一起使用，编译有限写入分支，不会安装或执行。首次 route-trial 之前，应集中完成签名身份正反测试、服务批准/撤销和原生路由自动撤销验证；未经批准不得把它用于日常分流或远程唯一控制通道。

服务联调时使用本次精确控制 App（不是旧 ExternalPreview），由本机操作员将其放入 /Applications，再打开页面并点击“申请系统授权”；系统要求管理员批准。不得用 sudo 启动 GUI，不禁用 Gatekeeper/SIP，不直接加载裸 Helper。控制 App 与 Helper 拒绝 ad-hoc 或错误团队/ID；身份检查失败不要降低要求。

## 已接入的页面流程

添加域名或 IP 并保存 → 开启分流 → 必要时申请系统授权 → 核对本次目标、网关与接口 → 确认开启 → 关闭分流。默认试验限时 60 秒，持续试用构建依靠应用心跳维持。

prepare 与 apply 前，页面重新读本机方案文件比较版本与完整内容；Helper 自己重新读取网络并在原生事务启动时复核基线，消息不能指定任意网关或接口。预检只保留 15 秒一次性票据；注册成功不会自动准备或应用。普通签名构建 canApply=false，不能通过界面授权写入。

已应用只表示原生添加确认和读回通过；实际 DIRECT/VPN 流量另验。停止返回闭合/零回执及快照对照，不等于全系统或 DNS 行为恢复。配置变化、睡眠、心跳丢失、控制台用户变化或连接断开会请求停止；同步系统调用和进程崩溃仍可能让清理延迟/失败。

遇到 recoveryRequired、失联或清理不明，不重试应用、不注销后强行重装、不 rm 标记或 flush 路由。现有标记会阻断新的 Helper 会话；当前未提供跨进程重建删除权或 GUI 一键恢复。使用已有受控审计/人工恢复流程，不能把程序重启当成已恢复。无未确认会话时，页面注销会先做服务端 quiesce，再请求系统注销；不会删除规则文件或恢复标记。

## Recovery UI（03D）

Helper 启动发现旧 active marker 时继续锁定新会话。控制 App 可执行“核查恢复状态（只读）”：Helper 读取既有 root 私有记录、重新采集当前路由，只返回候选总数和仍存在/歧义数量，不回传真实地址。

只有一次核查结果为“候选存在记录，但当前候选及更具体路由均未发现”时，页面才开放“重新核查并清除恢复标记”。清除动作再次读取同一 marker 并重新采集网络；第二次仍为零残留时只删除本工具 marker。它不调用 RTM_DELETE、不改 DNS、不删除锁文件，也不会把旧 marker 转成路由所有权。

若第二次观察出现候选/歧义，marker 保留，页面继续 recoveryRequired；没有“一键强删”。人工恢复仍只在既有受控流程中进行。

## 待验收

新的 Mac 完整构建、真实双向签名/XPC、管理员批准、客户端退出/失联、Helper 启停、实际路由添加与自动撤销均未由离线回归证明。03A 的用户验证通过只覆盖此前反馈范围。OpenVPN 导入尚未实现；不把本批当成完整 v0.1。

## 持续 IP 分流试用构建

用户要求进入实际试用；ADR-EX-INT-05 增加显式 `--route-trial --sustained` 签名选项。仅 `--route-trial` 仍为原 60 秒实验；默认构建仍不可写路由。试用构建采用 Release 同时编译 App 和 Helper，不通过用户 IPC 传入期限。

```sh
/bin/bash dev.sh external-helper-build --identity '<本机 Developer ID 身份>' --team-id '<本机 Team ID>' --route-trial --sustained
```

持续模式保持 App 运行和有效心跳，不会每 60 秒结束；停止、App 失联、睡眠、观察失败或网络变化仍请求撤销，不自动重连。关窗口与退出 App 不同，退出前应停止。规则仍限单次最多 8 项、/24–/32、总共 2048 地址。[EX-INT-10 历史真机样本](evidence/ex-int-10-route-domain-realmachine.md)只覆盖当时的环境。DOMAIN/DOMAIN-SUFFIX 规则在 prepare 时由 Helper 经系统 resolver 解析为 /32 直连提案并标注来源域名（suffix 仅 apex），解析失败、零可用记录或落入 fake-ip/保留段整体拒绝；sustained 会话每 60 秒在后台重解析并按 diff 增删自有路由，失败保持现状。DOMAIN-KEYWORD/APPLICATION 仍仅保存、整体拒绝。原默认路由和 DNS 不由本工具改写。若提示恢复，使用恢复页核查，不反复开始。完整发行稳定性未完成，先按受控试用收集反馈。

## 协议版本与服务名

ADR-EX-INT-06 起控制协议为 schema=2：每个请求必须携带按客户端连续递增的 `sequence`（无序号或跳号拒绝为 invalidRequest），且 schema 不等于当前版本的请求由端点在解码失败路径直接应答 `refused/protocolMismatch`，客户端据此报 `protocolMismatch` 而不再误报 `authentication`。特权服务名升级为 `io.github.xiaodou997.VPNSplitter.ExternalHelper.v2`（plist 同步改名），避免与旧 v1 同名服务产生协议漂移；v1 与 v2 客户端/Helper 互不兼容，升级时必须从同一提交同时重建并替换 App 与 Helper，旧 v1 注册需单独注销。
