# External Flow Bypass 开发入口

EX-FLOW-01 的目标不是立即替换现有 Route Bypass，而是先验证 macOS Transparent Proxy 在第三方 VPN 已连接时能否稳定提供规则所需的 flow 元数据。当前已有 first-match 规则核心、TCP/UDP provider、签名并公证的 App + systemextension、显式控制器以及主程序只读报告桥；FLOW-01F 已完成一次本机 pass-through 与第三方 VPN 共存验证。FLOW-02 已实现 TCP DIRECT relay 数据面（匹配规则的 TCP flow 由 provider 绑定物理接口直连复制，fail-closed），TCP 直连与暂停闭环已有真机样本（[ex-flow-02-realmachine.md](evidence/ex-flow-02-realmachine.md)、[ex-int-09-isolation-guard.md](evidence/ex-int-09-isolation-guard.md)）；FLOW-03 已实现 UDP DIRECT relay 数据面（endpoint 键控有界 relay，仅应用/域名规则接管 UDP，离线测试通过、真机未验证）。**完整验收矩阵（UDP/QUIC 真机出口对照、DNS、睡眠/切网、hostname 缺失分析）未完成，仍不得宣称可用**。

## 本机单应用对照

[EX-FLOW-04A 操作与限制](evidence/ex-flow-04a-wg-int-11.md)列出构建号 3 的入口与待验项。现有控制版可从本机应用列表单独导出一条实验规则。新探针使用 v2 统计，按固定的五种来源类别汇总 TCP、UDP、可见域名和应用首条命中数。主机名缺失而实际跳过域名规则的连接单独计数。命中不代表实际出口。旧探针只提供旧计数。

## 当前安全入口

普通用户执行：

```bash
git pull --ff-only && \
/bin/bash dev.sh external-flow-test && \
/bin/bash dev.sh external-flow-build
```

`external-flow-test` 运行 ExternalFlowCore Debug/Release 与合同测试，不激活 Network Extension。`external-flow-build` 现在生成隔离 Xcode 工程并构建 unsigned 的 Flow Probe App + `.systemextension`；不会签名、安装、注册配置、打开 App 或启动 provider。成功摘要明确包含：

```text
schema=external-flow-build-v5
compile_link=PASS
execution=NOT_RUN
network_settings=NOT_APPLIED
extension_activation=NOT_REQUESTED
signing=UNSIGNED
flow_copying=TCP_UDP_TRIAL
```

## FLOW-01 provider 行为

`ExternalTransparentProbeProvider` 设置 outbound TCP + UDP Transparent Proxy 匹配规则（另有 `excludedNetworkRules` 把目的端口 53 的 DNS 流量排除在代理外）并观察进入 `handleNewFlow` 的 flow。它只累计以下计数，不记录或回传真实域名、App ID、IP、端口或报文：

- flow 总数；
- TCP / UDP 类型计数；
- 是否出现 `sourceAppSigningIdentifier`；
- 是否出现 `remoteHostname`；
- TCP remote endpoint 可见性。

`handleNewFlow` 的行为取决于是否装载了 DIRECT 规则：无规则（或规则无效）时始终返回 `false`，即纯 pass-through 探针；有规则时仅匹配 DIRECT 的 TCP/UDP flow 进入 relay，其余仍返回 `false`。返回 `false` 表示该 flow 继续由系统连接最终目的地；纯探针模式不打开 `NWConnection`、不读取/写入 flow 字节、不宣称 DIRECT。

包含 App/域名规则的真正执行仍需受控样本验证。FLOW-01F 已确认 Transparent Proxy 与原第三方 VPN 共存、来源 App signing identifier 在本次累计样本中可见；hostname 在约 38% 的累计样本中可见。必须先分析缺失场景和无法观察时的降级行为，不能把 Probe 观察直接当作 DIRECT 执行能力。

## FLOW-02：TCP DIRECT relay 数据面（已实现，TCP 样本真机通过；完整验收矩阵未完成）

按 ADR-EX-FLOW-02 实现，仅 TCP、判定同步执行异步、fail-closed：

- 主 App「Flow 实验」页显式导出当前方案启用规则到本机 Flow 桥（`rules.json`，0600 原子写、有界校验）；Flow Probe App 显式「重载规则并更新探针配置」写入 providerConfiguration；重启探针后生效。
- Provider 在 `startProxy` 解码并编译规则；无效规则集整体拒绝并回退纯探针（`rulesRejected` 计数）。
- `NWPathMonitor` 维护当前物理接口（wifi/wiredEthernet 恰好一个）；不唯一时 DIRECT 判定一律回 `false`（`relayRefusedInterface` 计数）。
- 匹配 DIRECT 的 TCP flow：先经 `NWConnection` 绑定 `requiredInterface` 物理接口连接原目的，连通后才打开 flow，双向复制（并发上限 64、单块 64KB；空闲规则见 ADR-EX-FLOW-12）。打开/复制失败、超限、超时一律关闭该 flow 并计数，不回退到 VPN 路径。
- 未匹配 flow 与无规则时维持 pass-through（UDP 接管规则见 FLOW-03）。
- 报告新增纯计数：`rulesLoaded`、`relayStarted/Active/Completed/Failed/Cancelled`、`relayRefusedInterface/Limit`；仍不含 hostname、App ID、IP、端口或报文。
- 循环避免依赖「provider 自建连接不被自身透明代理回捕 + requiredInterface 绑定」双保险，属真机必验项。

## FLOW-03：UDP DIRECT relay 数据面（已实现离线，真机未验证）

按 ADR-EX-FLOW-03 实现，与 TCP 共用 gate、pause 语义与同一并发注册表（合计上限 64）：

- 拦截面增加一条 outbound UDP 规则；未匹配的 UDP flow 与 TCP 一样返回 `false` 交还系统/VPN，不计 relay。
- UDP flow 在 `handleNewFlow` 时没有远端 IP，descriptor 的 destination 恒为 nil：**只有 APPLICATION/DOMAIN 类规则能接管 UDP**，仅 IP-CIDR 命中的 UDP flow 继续走原 VPN（有意的非对称，不接管后再后悔）。
- 接管后打开 flow，`readDatagrams` 按远端 endpoint 分组，每 endpoint 一条绑定物理接口的 `NWConnection`（UDP）；响应经 `writeDatagrams` 写回并保留来源 endpoint。单 flow endpoint 上限 8（满时替换安静 10 秒以上的端点，否则只丢弃新端点的报文，见 [ADR-EX-FLOW-13](adr/ADR-EX-FLOW-13-active-flows.md)）、单 datagram 上限 65535 字节，超大 datagram 关闭 flow 并计入 `relayUDPFailed`。
- 应用关闭套接字或 75 秒空闲（复用 relay `idleTimeout`）为正常结束，计 `relayUDPCompleted`；错误/取消仍 fail-closed。
- 报告只新增纯计数：`relayUDPStarted/Active/Completed/Failed/Cancelled/RefusedLimit`；不记录 endpoint、域名、App ID 或 payload。
- DNS 在拦截层排除：`excludedNetworkRules` 排除目的端口 53（TCP/UDP），DNS 流量完全不进入透明代理——DNS flow 的 remoteHostname 会被 DOMAIN 规则匹配，且接管前看不到端口，不能用规则判断代替（真机实测 fake-ip DNS 被误接管导致解析失败）。
- 真机出口对照（STUN 绑定回包读出口 IP）通过前不宣称 UDP 分流可用。

## 规则核心

`ExternalFlowPolicy` 复用 Rule V2 的顺序，支持 IP-CIDR、DOMAIN、DOMAIN-SUFFIX、DOMAIN-KEYWORD 和 APPLICATION 的 first-match。APPLICATION 在执行前必须由 UI 的软件名搜索解析为稳定 signing identifier；未解析直接阻断。

当前所有匹配动作仍只有 DIRECT 意图；未匹配 flow 返回 `systemDefault`，含义是交给系统/原第三方 VPN。FLOW-01 不执行这个 DIRECT 意图。

## FLOW-01C：显式激活/配置控制器

Flow Probe App 现在包含独立控制器，但没有任何自动启动行为。用户必须依次显式执行：

1. “请求激活 System Extension”：仅提交 `OSSystemExtensionRequest.activationRequest`。App 不在 `/Applications` 时直接拒绝。
2. “保存禁用状态的探针配置”：使用 `NETransparentProxyManager` + `NETunnelProviderProtocol`，写入本探针 bundle ID，`isEnabled=false`，不启动 provider。
3. “启动探针”：重新加载已保存配置，显式启用后调用 `startVPNTunnel()`。
4. “停止探针”：只请求停止连接，保留配置和扩展安装状态。
5. “移除探针配置”：停止连接并移除本应用的 Transparent Proxy preference；不自动停用 system extension。

Apple 文档要求 system extension 从 App bundle 的 `Contents/Library/SystemExtensions` 激活，并在激活时校验 App 位置、签名和 entitlement。Developer ID 分发还要求公证；unsigned 构建只能做编译/打包证据，本地 Developer ID 验签也不能替代系统接受。不要通过关闭 SIP 或 Gatekeeper 绕过公证。[Apple System Extensions](https://developer.apple.com/documentation/systemextensions/)

App/extension entitlement 使用 Developer ID system-extension 形式的 `app-proxy-provider-systemextension`。本机 profile 与签名产物已验证，见 [签名材料证据](evidence/ex-flow-01f-signing-materials.md)；系统激活另验。

## 应用规则选择器

External 主界面的 APPLICATION 规则不再要求用户手写 Bundle ID。点击“选择应用…”会只读扫描 `/Applications`、`/System/Applications` 和用户 Applications 目录，候选必须通过代码签名有效性检查并取得 Signing ID。

规则保存两项信息：

- 用户可读显示名；
- 稳定 `applicationIdentifier`（Signing ID）。

不会保存应用文件路径。用户手动修改显示名时旧 Signing ID 会立即清除，避免 UI 指向新名字而执行仍匹配旧 App。未绑定稳定身份的 APP 规则可以保存草稿，但 FlowPolicy 不允许执行。

## FLOW-01D：主程序脱敏报告桥

Flow Probe App 与主 External App 是不同容器。Apple 的 `NETransparentProxyManager.loadAllFromPreferences` 只返回与“调用 App”关联、此前保存的 Transparent Proxy 配置，因此主程序不直接加载或控制 Flow Probe App 的 preferences。

FLOW-01D 使用单向诊断桥：

```text
Transparent Proxy Provider
        ↓ provider message: probe-report-v2
Flow Probe App
        ↓ user-local snapshot.json (0600)
VPN-Splitter 主程序 / Flow 实验
```

Probe App 只有用户点击“刷新并发布脱敏报告”时才执行：加载自己的配置；若连接为 connected 且 connection 能作为 `NETunnelProviderSession`，发送 `probe-report-v2`；解码有界计数；写入 `~/Library/Application Support/io.github.xiaodou997.VPNSplitter.FlowProbeBridge/snapshot.json`。

快照只含：

- 配置数量、是否 enabled、连接状态；
- 报告时间；
- 总/TCP/UDP flow 数；
- 有 App Signing ID / remoteHostname / remote endpoint 的 flow 数。

不含真实 hostname、Signing ID、Bundle ID、IP、端口或 payload。主程序只读该文件，不能通过它启动/停止 provider、保存 preferences 或取得任何 route/flow 执行权限。同一用户下的其他进程理论上可以伪造诊断文件，因此它只用于 UI 能力观察，不能作为安全授权或实际出口证明。

主程序 Flow 页面不会直接访问 `NETransparentProxyManager`；点击“读取最新本机报告”只读取快照，并对超过 5 分钟的结果标记为旧报告。

## EX-INT-08/09：relay 热暂停与 VPN 隔离守卫

Flow Probe App 另有两个显式控制面（均无自动启动）：

- 「暂停/恢复 DIRECT relay」（EX-INT-08）：经 `relay-pause-v1`/`relay-resume-v1` 两个无参数 provider message 热切换；暂停时匹配 DIRECT 的 TCP flow 被**关闭**（fail-closed）而非交还系统路径，未匹配 flow 不变。暂停是运行时状态，不写 preferences，重启探针即清除。
- 「VPN 隔离守卫」（EX-INT-09，试验）：用户显式开启后，守卫轮询复用 watchdog 只读采集判断第三方 VPN 路由形态，可选对探测目标做 VPN/物理双路裸 TCP 对照探测（只握手、不发送数据；目标命中 DIRECT 规则时拒绝启动）。判定 VPN 断开（路由形态消失）或断流（VPN 路径连续 2 次探测失败）时自动暂停 relay，恢复后自动解除——只解除守卫自己发起的暂停，手动暂停不被接管。不持久化状态、不阻止系统睡眠、需要 App 保持运行。真机断开/重连自动隔离闭环证据见 [ex-int-09-isolation-guard.md](evidence/ex-int-09-isolation-guard.md)。

## FLOW-01E：签名构建与 round-trip 诊断

默认 `external-flow-build` 仍是 unsigned、只构建不安装。需要进入真实 System Extension 联调时，先执行只读库存检查：

```bash
/bin/bash dev.sh external-flow-signing-preflight --team-id <10位TeamID>
```

该命令只读取 `security find-identity` 和已安装 provisioning profile，筛选：

- Developer ID Application identity；
- Flow Probe App bundle ID 对应的 profile；
- Flow Probe Extension bundle ID 对应的 profile；
- Team ID 一致；
- profile entitlement 包含 `app-proxy-provider-systemextension`。

它不导入/删除 profile、不修改钥匙串、不签名、不改网络。

库存齐备后，签名构建显式要求四项：

```bash
/bin/bash dev.sh external-flow-build --sign \
  --identity "<Developer ID Application identity>" \
  --team-id "<TeamID>" \
  --app-profile "<Flow Probe App profile 名称>" \
  --extension-profile "<Flow Probe Extension profile 名称>"
```

签名模式使用 DeveloperID configuration。Xcode 成功后构建器还会单独验证主 App 和嵌套 systemextension：

- exact bundle identifier；
- exact TeamIdentifier；
- `codesign --verify --strict`；
- 签名中的 Network Extension entitlement 含 `app-proxy-provider-systemextension`；
- 主 App 签名含 `com.apple.developer.system-extension.install=true`；
- extension 不得带 system-extension install entitlement；
- 嵌套扩展文件名与 bundle ID 对应。
- App 与扩展均带 Apple 安全时间戳，以供公证服务验证。

通过只表示“本地产物签名结构已验证”。构建器仍不会复制到 `/Applications`、打开 App、提交 activation request、保存 Transparent Proxy preference 或开始 probe。Apple 还会在真正激活时重新校验 App 位置、同 Team 签名、entitlement、extension identifier、公证状态和扩展自身的 `NSSystemExtensionUsageDescription`，因此**单次构建输出**继续标为 `system_acceptance=NOT_RUN`。本机 FLOW-01F 已另外完成公证、系统批准、pass-through Provider 往返和第三方 VPN 共存验证，见 [真机证据](evidence/ex-flow-01f-native-activation-attempt.md)。

签名成功摘要升级为 `external-flow-build-v5`，并区分：

```text
signing=LOCAL_DEVELOPER_ID_VERIFIED
system_acceptance=NOT_RUN
provider_roundtrip=NOT_RUN
flow_copying=TCP_UDP_TRIAL
```

FLOW-01E 同时把 provider message 结果细分为 `pass / not_connected / unsupported_session / no_response / send_failed / invalid_response`。只有 `pass` 允许携带 provider report，主程序 Flow 页面直接显示该状态。

## 下一阶段

FLOW-02/03 真机验证：签名构建 → /Applications → 系统激活 → 导出规则 → 受控样本（单条 DOMAIN 规则 + curl 对照 TCP 出口 IP、STUN 绑定回包对照 UDP 出口 IP；单条 APPLICATION 规则）→ 验证出口为物理接口、TCP/UDP relay 计数、VPN 共存、循环检查（provider 自建连接不被回捕）、停止后无残留。随后单独验证 DNS、睡眠/切网、VPN 重连与 IP-CIDR 不接管 UDP 的非对称表现。任何 requiredInterface/来源身份/hostname 能力无法稳定验证，都必须保留为不可用，而不是退化成全局 IP 路由。
