# VPN-Splitter 产品统一与整合实施计划

2026-12-21 · S4-04 · 源码基线 `main@3a6c8cd` · **当前第一优先级为 P3 第三方 VPN 按应用直连**

**交付目标是一个持续升级的 `VPN-Splitter.app`。** 打开后始终进入新版分流窗口。切换第三方 VPN 与 WireGuard 时，窗口、规则编辑方式、状态和恢复入口保持一致。用户不需要判断该打开哪个测试工程。

当前试用从[构建号 6 的签名控制版](evidence/s4-04-consumer-swiftui.md)进入。[统一运行候选](evidence/s4-04-unified-runtime.md)仅供集成验证。下文 P0～P4 是 S4-04 的工作安排，原 [S0～S5 验收要求](roadmap.md)继续生效。优先完成按应用直连和第三方 VPN 的稳定性，再继续 WireGuard 接入和恢复。OpenVPN 留在 Backlog。

| 里程碑 | 用户能验证什么 | 前置条件 |
| --- | --- | --- |
| 统一窗口 | 同一窗口选连接方式、保存应用、检查两种方向的规则 | P1，可与 P0 签名验证并行 |
| 统一试用版 | 只打开一个 App，分别验证第三方 VPN 和 WireGuard 的地址分流、停止及恢复 | P0、P1、P2、P4 通过 |
| 按应用直连 | 同一目标下，选中应用与对照应用走不同出口 | P3 独立通过，仅在已验证的第三方 VPN 环境开放 |

**P2.5 · 设计已确认，原生窗口已接入**　[高保真交互稿](design/consumer/README.md)覆盖首次选择、两种连接、规则、应用、设置和恢复，共 41 个离线场景。[原型验证](evidence/s4-04-consumer-design.md)只检查交互和排版。[原生实现和验证](evidence/s4-04-consumer-swiftui.md)单独记录。P2.3 现场验收和 P3 应用分流门槛不变。

## 1. 下一版打开后应该能做什么

1. 左侧「连接方式」选择「使用已有 VPN」或「WireGuard」。始终显示当前方案、默认出口和例外目标的方向。
2. 右侧保留「网站与 IP」「应用」、方案管理及规则导入导出。选择应用时可搜索本机软件，保存显示名和签名标识。未开放执行时显示「仅保存，未参与分流」及原因，新增项默认停用。切换连接方式后仍能找到原方案。
3. 主按钮随当前方式显示「开启分流」或「连接 VPN」。执行前展示本次影响、不可执行项和所需授权。未接入运行组件时只提供真实可用的检查动作。
4. 停止后能看到哪些更改已撤销、哪些仍需核查。诊断、恢复和设置沿用现有入口。开发者工具不占用日常操作区。

| 当前选择 | 默认出口 → 选中目标 | 首轮可接入的规则 | 明确限制 |
| --- | --- | --- | --- |
| 使用已有 VPN | 原 VPN → 物理直连 | 受限 IPv4、域名解析出的 IPv4 | 原客户端负责连接。后缀仅解析填写的域名本身，共享 IP 可能受影响。原 DNS 保持不变 |
| WireGuard | 直连 → WireGuard | IPv4 地址或网段，经对端范围和冲突检查 | 首轮仅单对端、数字 IPv4 端点、无 DNS 字段。域名、应用、默认走 VPN 的规则均未开放执行 |

**防止方向颠倒的验收例子**　同一个测试目标在第三方 VPN 方案中标为「直连」。切换到 WireGuard 时只能看到其自己的「走 VPN」列表。切回时原目标、顺序和开关保持不变。导入旧版直连文件时明确归入第三方 VPN 方案，禁止按当前标签自动反转动作。

## 2. 现有工程和复用范围

仓库中直接维护两个 Xcode 工程，分别是 macOS 主工程和 LocalDev。加上 Swift 包和脚本生成的应用，按用户能打开的窗口归为四组。控制版与只读预览共用 UI，WireGuard 运行版从主工程生成。

| 入口 | 已有实现 | 整合处理 |
| --- | --- | --- |
| `external-helper-build` 控制版、`external-run` 只读预览 | [主窗口和菜单](../Packages/ExternalCore/Sources/ExternalPreview/ExternalPreviewApp.swift)、[规则编辑](../Packages/ExternalCore/Sources/ExternalPreview/ExternalProfilesPanel.swift)、[连接草稿](../Packages/ExternalCore/Sources/ExternalPreview/ExternalConnections.swift) | 以这套 UI 为基准。提取共用视图，拆开当前[主按钮与 Helper 的直接绑定](../Packages/ExternalCore/Sources/ExternalPreview/ExternalNavigationView.swift)。保留预览的只读边界 |
| `provider-build --sign` WireGuard 联调版、S1 基础工程 | [独立标签页](../apps/macos/App/ManagedConfigurationView.swift)、[正式保存与连接](../Packages/ProviderConfiguration/Sources/ProviderConfiguration/ManagedNativeApp.swift)、[运行工程生成器](../tools/provider/runtime_project.py) | 复用正式配置、凭据、连接、Packet Tunnel 和停止流程。旧标签页及扩展加载测试保留为内部工具 |
| `external-flow-build` Flow Probe | [来源应用匹配和转发](../Packages/ExternalFlow/Sources/)、[单应用对照](evidence/ex-flow-04a-wg-int-11.md) | 负责验证来源身份、出口和停止恢复。常规试用不依赖用户另开探针 |
| `run` LocalDev | [独立模拟工程](../apps/macos/LocalDev/)、[AppCore](../Packages/AppCore/Sources/AppCore/) | 复用结构解析、编辑校验和合成测试。模拟状态、演示连接和旧凭据留在原工作区 |

已有[第三方 VPN 双出口](evidence/ex-int-03b-route-trial-dual-egress.md)和[域名撤销](evidence/ex-int-10-route-domain-realmachine.md)样本。新版窗口、[分段默认路由](evidence/ex-int-14-segmented-default.md)与统一包须分别验证。WireGuard 联调版已有构建验签记录，握手、实际出口和独立恢复仍待验证。

## 3. 实施顺序与通过条件

### P0　固定基线，提前验证签名方案

- [x] **P0.1** 盘点窗口、数据和现有构建。静态复核确认当前 WireGuard 主程序不满足现有 Helper 的调用方要求。结果和三个身份方案见 [ADR-020 提案](adr/ADR-020-unified-product-host.md)。
- [x] **P0.2 · 仅打包结构通过，签名身份留待 P2** 在独立构建目录验证候选主程序能同时打包 Helper 和 Packet Tunnel。列出主程序、服务、扩展的签名、授权、版本和旧版兼容条件。默认只构建和核对，不安装、不注册、不连接。失败时记录阻塞项，继续 P1。
- [x] **P0.3** 在首批改动中分别校验 S1 基础窗口与 WireGuard 联调窗口的标题，保留开发工具隔离检查。为产品窗口单独验证规则入口和操作行为，避免把内部工具的标签页布局强加给产品。

### P1　先解决切换版本就找不到功能的问题

- [x] **P1.1 · 首个实现提交**　在现有新版窗口增加连接方式选择和按方式区分的规则能力表。统一规则页、菜单和快捷键的判断。用合成数据验证两种方向、应用仅保存、启用不支持规则时整套拒绝。先保留现有 External 运行路径，WireGuard 只显示范围检查。
- [x] **P1.2 · 离线与离屏验证**　提取共享视图和编辑状态，接入第 4 节的草稿保存。对照浅色、深色、最小窗口、重启、切换和未保存编辑。原方案管理、批量添加、文件交换、应用选择、设置及恢复入口逐项回归。

**通过条件**　用合成配置在同一窗口完成「选应用 → 保存 → 切 WireGuard → 添加 IPv4 目标 → 检查范围 → 选应用并保存 → 切回 → 重开」。两个方案的内容和方向保持正确，应用项均可找回且显示停用。全程不申请 Helper 或扩展授权，不写网络设置、不访问真实凭据。P1 可验收界面，不标记 WireGuard 可连接。

### P2　将两种运行方式放进同一个 App

P2.1、P2.2 已提交候选实现。单一主窗口、互斥检查、配置绑定、握手信号和恢复摘要已完成构建与离线回归。下列勾选项保留到系统批准、运行时身份与流量验证完成，详见[本批证据](evidence/s4-04-unified-runtime.md)。

- [ ] **P2.1**　在 P0.2 的候选包内接入单一会话控制。保留 External 的只读检测、授权、预检、二次确认、心跳、停止与恢复。核对[自动检测中的固定应用标识](../Packages/ExternalCore/Sources/ExternalPreview/ExternalDetection.swift)。先以合成输入验证状态，再按 ADR-020 验证真实身份和旧版拒绝，确定产品身份后才开放写入。
- [ ] **P2.2**　从同一窗口调用 `ManagedAppWorkflow`。依次核对已保存版本、重新选择所需原始配置、检查目标、明确授权保存、交付检查、确认连接。复用[正式材料校验](../Packages/ProviderConfiguration/Sources/ProviderConfiguration/ManagedWireGuardInput.swift)和[运行会话](adr/ADR-WG-INT-10-provider-runtime.md)。补齐重开后的真实状态读取、握手证据与停止后的独立路由和 DNS 核查。
- [ ] **P2.3**　同一签名包分两轮验证。先测第三方 VPN 的 IPv4 和域名例外、VPN 对照与撤销。再由用户在原客户端断开第三方 VPN，确认环境允许后测 WireGuard。每轮保留独立恢复办法。

**通过条件**　两轮都用新建连接核对目标与对照的实际出口。WireGuard 还须有真实握手及目标服务可达证据。停止后独立复查路由、DNS 和会话状态。授权拒绝、重复点击、崩溃重开和切换中断均不能叠加会话。任一轮失败，保留可用的控制版，联调包留在开发流程内。

### P3　第一优先级 · 按应用分流

2026-12-21 按用户确认的顺序提前实现应用会话。沿用原客户端，指定应用直连，其他应用跟随系统。不得与 Route 分流或 WireGuard 会话同时运行。

- [x] **P3 开发接入**　[EX-FLOW-05](evidence/ex-flow-05-application-session.md) 将共享 SwiftUI 主窗口、多应用规则、授权与确认、透明代理、TCP/UDP 转发、续期和停止接入同一个内部宿主。执行权限与日常试用分开，仍须完成以下实测。

- [x] **P3 浏览器试用准备**　[EX-FLOW-06](evidence/ex-flow-06-browser-trial.md) 绑定同一安装包内的 Chrome 助手，提供独立方案和 Firefox 对照步骤。真实出口与停止恢复不计入此项。
- [ ] **P3.1**　按 [EX-FLOW-04B 试验步骤](evidence/ex-flow-04a-wg-int-11.md)准备匹配的签名、描述文件、公证与系统批准。先无规则测基线，再只启用应用 A。A 和对照应用 B 向同一受控公网地址、同一端口分别新建 TCP、UDP 连接。排除同目的地址的直连路由干扰。
- [ ] **P3.2**　逐轮核对来源身份、首条命中、转发和服务端出口。要求 A 直连、B 保持原 VPN，停止后两者恢复基线。验证 DNS 端口排除、身份缺失、暂停、断开、切网和睡醒。仅有计数或局域网成功不通过。
- [ ] **P3.3**　依据 [ADR-EX-FLOW-05](adr/ADR-EX-FLOW-05-application-session.md) 的内部接入结果，确认正式宿主身份、支持环境、规则组合、扩展控制和退出恢复。在主程序内重复对照后才按实测范围开放。无法保证首条命中顺序的混合规则整套拒绝。

[TCP](evidence/ex-flow-02-realmachine.md) 与 [UDP](evidence/ex-flow-03-udp-relay-realmachine.md) 已有局域网转发样本，现有第三方 VPN 样本的强制策略限制公网直连。受限时保留「仅保存」，不绕过强制策略。

**WireGuard 按应用走 VPN 另行评估。** 现有 WireGuard 只按目的地址选路，无法区分访问同一地址的两个应用。先评估能否在单隧道和既有权限边界内可靠识别来源，再决定是否立项。若可行，须独立证明同一目的地的 A 走 WireGuard、B 保持直连，停止后恢复。第三方 VPN 的实验结果不能代替这项验证。

### P4　固定唯一试用入口和升级流程

- [ ] **P4.1**　复用现有构建脚本，在 `dev.sh` 增加一个产品构建入口，具体命令随实现发布。一次从同一提交构建主程序和配套组件，校验版本、源码清单、签名与权限。产物只有一个面向用户的 App。内部命令保留，构建失败时禁止改发联调包。
- [ ] **P4.2**　覆盖干净安装、从控制版升级、已保存 WireGuard 配置、旧服务仍注册、升级中断、返回旧整包和再次升级。核对实际加载的组件版本和规则，执行第 5 节回归。README 只推荐一个产品入口。

**交付条件**　P0、P1、P2 和 P4 全部通过后，可交付范围明确的统一试用版。P3 未通过须在应用页和版本说明中标明仅保存。正式发行另验 Developer ID、公证、DMG 和 S5 全部条件。

## 4. 数据延续、会话与回退

| 数据 | 升级处理 | 失败时 |
| --- | --- | --- |
| [ExternalProfiles](../Packages/ExternalCore/Sources/ExternalCore/ExternalProfileStore.swift) | 沿用原目录、版本检查和锁。保留方案 ID、顺序、应用签名标识与停用状态 | 损坏、未来版本、并发变更均阻止覆盖，保留原文件和未保存输入 |
| ConnectionDrafts | 原草稿只含无密钥的结构。新增 WireGuard 目标和停用的应用草稿单独版本化，关联草稿 ID。显式保存前不发布给系统 | 原文件缺失时仍能查看结构。关联失效不得把目标绑定到同名新配置 |
| Managed 正式配置 | 首轮允许多份草稿、一个正式选中版本。核对身份和系统选择后，按原私有 Keychain 事务处理。显示编辑稿与已发布版本差异 | 旧凭据不可访问时明确提示重新导入。保存结果未知时阻断连接并重新核对，不删旧记录 |
| LocalDev、Flow 实验文件 | 保持独立，禁止自动扫描迁移凭据、实验规则或连接状态 | 原文件、锁和恢复记录保留，不清空或降级 |

**切换与退出**　编辑或更换方案使旧预检失效。活动期间先停止并确认清理，再允许切换。停止直连例外后原 VPN 仍可能在线，此时可编辑 WireGuard，但不得启动第二条隧道。关闭窗口保留会话，显式退出结束自有会话，原第三方 VPN 由原客户端控制。重开先核查 Helper、扩展与恢复状态，状态不明时仅允许诊断和恢复。主程序不得自动重连、重放旧票据或按旧路由表回写。

**升级和回退**　先识别是否实际安装及注册过服务。已注册时由原版本停止、核查恢复、按需注销并退出，再整体替换。存在残留或归属不明时暂停。回退使用兼容的完整旧包和后续 Git 提交，保留新数据。禁止混装组件、删锁、放宽 ACL 或恢复旧 JSON 覆盖新凭据引用。

## 5. 回归与交付记录

| 验收对象 | 必做检查 | 追踪 |
| --- | --- | --- |
| 页面与规则 | 两种方向、文件往返、应用停用、混合规则整批拒绝、单会话与晚到回调 | RULE-02/05～07、UX-01～06、T-U02/03/05 |
| 身份与数据 | 正反签名样本、权限拒绝、合成秘密不进入日志和导出、升级中断 | SEC-01～03、T-E10、T-U01/04/07/09 |
| 第三方 VPN | 目标与对照出口、原 DNS、只撤销自有修改、崩溃和切网 | EX-01～08、T-E01～12 |
| WireGuard | 单对端 Include、越界拒绝、AllowedIPs 不变、真实停止恢复。Bypass 单独保留待验 | WG-01～06、T-W01/02/04/06/09，另列 T-W03 |
| 应用直连 | 同目的地双应用、协议分轮、停止还原、失败环境仍不可启用 | RULE-06/07、EX-FLOW-04B、T-E09、T-U03/05 |

每批先跑相关 Swift 包 Debug、Release（warnings-as-errors）和 Python 离线合同。涉及路由、DNS 或系统扩展的测试仅限现场授权、隔离环境和独立恢复方式齐备时执行。按[测试计划](test-plan.md)在 [evidence](evidence/) 分列文档目标、合入提交、编译、签名、安装授权、真机出口及恢复。缺条件写 BLOCKED，未执行写 NOT RUN，用户反馈写 USER_REPORTED。只记录脱敏结果。

### 计划编写时的基线

下述 S1 失败已在 P0.3 修正，复测结果见[本批证据](evidence/s4-04-unified-rules.md)。

2026-12-21 在 macOS 对 `3a6c8cd` 运行 `python3 -B -m unittest discover -s tests/<目录>`，覆盖 external、external_helper、external_execution、external_flow、provider、provider_runtime、localdev、s1 和 dev。共 222 项，220 通过、1 失败、1 跳过（仅 Linux 的负向测试）。

[S1 窗口测试](../tests/s1/test_scaffold.py)仍要求固定的 `WindowGroup("VPN-Splitter")`，而[主程序](../apps/macos/App/VPNSplitterApp.swift)已按运行模式区分联调标题。单独从 Git 导出复跑 S1，`3a6c8cd` 复现，前一提交 `aa32f8c` 通过相同检查。列入 P0.3。本次只更新计划和导航文档，未修改测试或应用，未重新编译、安装或执行网络验收。
