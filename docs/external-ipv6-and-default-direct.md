# VPN 应用能否按 IPv6 分流，能否默认直连？

2026-12-27 · EX-IP6-01 / EX-INCLUDE-01 · S2、S4 · EX-01～04、EX-07、T-D09、T-E02～05、T-E09、T-E11

范围是用户已经在另一个应用里连好的 VPN。2026-12-27 的[第一轮研究](evidence/ex-ui-07-external-research.md)只做离线实验。2026-12-28 更新，P1 已有默认关闭的试用实现，P2 进入兼容性规划，继续遵守 [ADR-001 D05](adr/ADR-001-v0.1-baseline.md)。

| 问题 | 判断 | 值得先验证的最小场景 |
| --- | --- | --- |
| P1 · 默认 VPN，选中项的 IPv6 直连 | 有条件可行。先区分原本就直连、走原 VPN、没有通路和无法判断 | 只读区分同一网站的 A 和 AAAA 选路。再验证一个已识别应用的新 TCP 连接，物理网卡原本就有可用的 IPv6 路径，不写 IPv6 路由 |
| P2 · 默认直连，选中项走第三方 VPN | 不能把现有匹配结果反过来用。首选原客户端提供的正式分流能力。透明代理只能进一步验证有限范围 | 用两个已核实身份的测试应用访问同一目标，观测是否能一条保留 VPN、一条直连。即使通过，也只说明两个应用的差异，仍不能解锁系统范围的“默认直连” |

## P1　第三方 VPN 的 IPv6

先实现[地区、网站和 IP](adr/ADR-EX-IP6-03-session-routes.md)，再加入[按应用和组件选择](adr/ADR-EX-IP6-04-application-sources.md)。IPv6 走代理会话内的临时规则，不添加系统路由。四类均未验证真实出口，见[现场测试单](mac-test-sites.md)。

2026-12-28 更新：[第一步的双栈选路诊断](evidence/ex-ip6-02-dual-stack-diagnosis.md)已实现并完成离线测试。下文描述研究时的起点和后续条件。IPv6 的真实应用转发仍待验证。

### 为什么要先分清原有出口

一个在用的 IPv4 隧道可能完全不处理 IPv6。也可能有独立的 IPv6 隧道路由，或由原应用阻止 IPv6。只看一条 IPv4 默认路由、网卡名或有没有 AAAA，都无法区分这些情况。[Apple 的路由说明](https://developer.apple.com/documentation/networkextension/routing-your-vpn-network-traffic)描述了两种地址族各自的包含和排除规则，以及强制选路与普通路由的关系。

| 观察结果 | 对用户说明 | 候选行为 |
| --- | --- | --- |
| AAAA 原本就直连 | IPv6 原本直连，未由 VPN 承载 | 不创建例外。未选中的 IPv6 也可能直连，不能显示“其他都走 VPN” |
| 原本走 VPN，有已核实且允许的物理 IPv6 出口 | 有机会让选中的 IPv6 直连 | 先在隔离环境验证双出口。观察到接口、有源地址或 TCP 就绪都不能单独判定成功 |
| 原 VPN 只提供 IPv4，或本地没有公网 IPv6 | 逐项显示现状，例如“IPv6 无可用直连路径” | 保留原策略。不关闭系统 IPv6，不替用户调整原 VPN 的限制 |
| 多接口、出口不明、网络刚变、更严格的 VPN 策略或冲突 | IPv6 走法无法确认或不支持 | 不开始新的 IPv6 分流。已经运行的候选暂停并重新核对，保留已确认的 IPv4 状态 |

### 代码能复用到哪一步

1. **识别和诊断。** [IPv6.swift](../Packages/PolicyCore/Sources/PolicyCore/IPv6.swift) 已有完整地址和前缀类型。[ExternalSystemSnapshot](../Packages/ExternalCore/Sources/ExternalCore/ExternalSystemSnapshot.swift)、[ExternalIPv4PathProbe](../Packages/ExternalCore/Sources/ExternalCore/ExternalIPv4PathProbe.swift) 及 [SiteQuery](../Packages/ExternalCore/Sources/ExternalPreview/SiteQuery.swift) 仍以 IPv4 为主。先给每个地址单独记录地址族、选路、接口作用域、可用源地址及快照代次。网络变化即作废。AAAA 为空、DNS 失败和 IPv6 路径未知分别显示，不用 IPv4 结论填空。系统代理、加密 DNS 和应用自行绑定网卡时，系统选路只作参考。
2. **应用和地区。** [代理入口](../Packages/ExternalFlow/Sources/ExternalFlowProvider/ExternalTransparentProbeProvider.swift) 目前只在自有隧道旁加入 IPv6 规则。用 VPN 应用时，[RegionRelay 和 RelayAdmission](../Packages/ExternalFlow/Sources/ExternalFlowProvider/RelayTunnel.swift) 各自也有限制。[地址队列](../Packages/ExternalFlow/Sources/ExternalFlowProvider/ApplicationRouteQueue.swift) 只能给 IPv4 请求路由。旧的应用计划和自有隧道计划不能混用。候选先用明确协商的新能力标记，从网络确认到启动都检查同一接口与代次，旧扩展或服务不得默默接受不认识的计划。复用地区库的 /64 查表，连接身份和路由归属仍保留全部 128 位。
3. **网站和手填地址。** [ExternalSites](../Packages/ExternalCore/Sources/ExternalCore/ExternalSites.swift) 目前只收 IPv4。普通网站只解析 IPv4。[SiteSplit.arrange](../Packages/ExternalCore/Sources/ExternalPreview/SiteSplit.swift) 对通配符在已有可用 IPv4 直连结果时只回这些 IPv4 地址，纯 AAAA 则保留原答案。只修改代理匹配或仅放开 IPv6 输入会导致不同入口结果不一致。以后需要普通域名和通配符都对 A、AAAA 做去重、更新、过期与共享地址检查，确认对应选路后再宣告生效。
4. **需要系统路由的场景另行评审。** [RouteRequest](../Packages/ExternalControl/Sources/ExternalControl/RouteService.swift) 的主机是 UInt32，网段限 IPv4 /24～/32。[C 实现](../Packages/ExternalExecution/Sources/CExternalRoute/external_route.c) 能识别无关的 IPv6 通知，不能据此为 IPv6 路由签发归属回执。若后续引入 /128，需先更新 ADR，联动服务协议、地址和接口作用域、网关、读回、租期、通知匹配、[恢复记录](../Packages/ExternalExecution/Sources/ExternalExecution/ExternalLeaseJournal.swift)、C 表容量和卸载。旧记录继续按原格式恢复。只有逐项完全一致的本应用记录可以撤销，有歧义就停止并保留。

### 建议的顺序和停止条件

- **第一步只诊断。** 双栈、仅 A、仅 AAAA、同域多地址异路由、同前缀多出口均有独立结论。查询只按用户操作进行，不访问网站、不持久化地址。IPv6 网关的作用域要和接口一起核对。
- **第二步仅验证按应用的 IPv6 直连。** 在允许直连的网络里，用已验证身份的新连接比较物理出口与原 VPN 出口。优先使用原本可用的物理路径。排除本应用、原 VPN 的控制与传输、接口已绑定的流、系统 DNS、局域网和特殊用途地址。即使落在 2000::/3 内也可能是[特殊地址](https://www.iana.org/assignments/iana-ipv6-special-registry/iana-ipv6-special-registry.xhtml)。首轮不把 NAT64、仅 IPv6 网络或 IPv4 映射地址算作已支持。
- **扩大范围前** 验证 UDP 实际回包和同一套接字的不同目的地址、地区、双栈竞速、切网与睡眠、权限撤销、代理退出和恢复。没有可用直连路径或已知强制策略时停止，不尝试换路由规避。没有地址级执行与回滚证据前，不开放网站或 IP 的 IPv6 分流。

## P2　第三方 VPN 下的默认直连

### 固定顺序能简化什么

[EX-INCLUDE-02 客户端和启动次序对照](evidence/ex-include-02-startup-order.md)核对了 ExpressVPN、StrongVPN、NordVPN。两种顺序最终下发相同的直连例外。现有「默认 VPN」推荐先连原 VPN，再开分流，最后新建业务连接。先开 VPN Splitter 也可以等连接。固定顺序便于核对和复现，不能改变原客户端的默认出口。

首选验证 ExpressVPN 的 Mac 图形界面能否对两个应用给出不同出口，测试时保持本项目分流关闭。随后只验证原客户端能否识别实际转发组件。命令行未确认能写入按应用包含规则。其余两家未确认同等 Mac 内置能力。三家均未完成真机验证，项目未解锁第三方“默认直连”。

### 2026-12-28 排期建议

把原来叫“局部 VPN”的功能列入 **P2 兼容性验证**。现在可以核对公开能力，现场验证排在 P1 双栈出口与恢复之后。「默认直连」继续带锁。保留“走 VPN”的清单，不把“不走 VPN”清单求补集。尚无满足下面条件的客户端样本。

| 阶段 | 范围和产出 | 继续条件 |
| --- | --- | --- |
| EX-INCLUDE-02 · 客户端能力 | 从[已有第三方样本](evidence/real-test-2026-12-26.md)开始，记录脱敏的客户端版本、协议和 macOS 构建。逐项查厂商文档，区分用户可手动配置的按应用分流、可由本应用正式调用的接口、只能全量接管。分别记录 IPv4、IPv6、TCP、UDP 和 DNS | 有文档支持且允许分流，能核对原客户端及其传输组件，才进入对应实验。只有手动开关时只提供设置指引，不能显示本应用已接管。强制策略或身份不明时停止 |
| EX-INCLUDE-03 · 两个应用 | 优先走原客户端的正式选择能力。原客户端只支持全量接管时，最多验证两个已核验应用的路径差异，不转发所有未知来源。选 A 走 VPN，B 作为明确授权的直连对照。两个应用访问同一受控目标，再互换选择。核对主程序、辅助进程、版本变化、原 VPN 自身重连和断开 | 两个方向的 TCP、UDP 实际出口均与各自基准吻合。基准相同或原 VPN 断开后仍显示成功，均不能通过。通过也只说明该样本下这两个应用可区分 |
| EX-INCLUDE-04 · 目标与混用 | 按下表验证网站、IP、地区与应用的并集。覆盖 DNS 刷新、共享地址、UDP 两种顺序、容量不足、代理退出、睡眠、切网及撤回 | 分类型列出通过和未覆盖项。未解析或身份未知不能推断为需要直连。不能保证清单外默认路径时保留锁定，不能提升为系统级能力 |
| EX-INCLUDE-05 · 开放评审 | 为已验证的客户端组合另写 ADR，列明限制、失效提示、退出与恢复证据，评估是否允许选择。其他组合保留当前提示 | 需要独立的清单外默认路径证据。只验证两个应用或只支持一种规则时，不能据此开放通用的“默认直连” |

核心对照只用两个可辨认出口。A 和目标 X 都在“走 VPN”的清单里，B 和 Y 都不在。四格分别用 IPv4、IPv6 和新建 TCP、UDP 验证。之后互换 A 和 B。X 分别换成网站、网段和地区。以下均为预期，尚未实测。

| 来源 | 目标 X | 目标 Y |
| --- | --- | --- |
| A | 走 VPN | 走 VPN |
| B | 走 VPN | 直连 |

每轮先记录基准，结束后核对原客户端的连接、路由、DNS 和代理配置。只保存是否符合基准及失败类别。没有现场授权、隔离网络及恢复办法时不执行。无法交付该组合时，保留使用配置文件的现有入口。

### 设计约束

目标是“清单中任意一项命中就走 VPN，其他直连”。当前“VPN 应用”要求原客户端已经接管流量。因此，**被透明代理放行的连接仍由系统选路**。放行既不能指定某个 VPN，也不能保证直连。[Apple 对透明代理的说明](https://developer.apple.com/documentation/networkextension/netransparentproxyprovider)还指出系统的 DNS 和代理设置仍然适用。不能用 DNS 的选择推断数据出口。

| 候选 | 分析与结论 |
| --- | --- |
| 原客户端支持选择应用、目标或提供正式集成接口 | 最接近目标。逐客户端、版本和协议核实能力。只支持按应用时，不能宣称网站和地区也受控。系统的 [NETunnelProviderManager](https://developer.apple.com/documentation/networkextension/netunnelprovidermanager/loadallfrompreferences%28completionhandler%3A%29) 只加载调用方保存的配置，没有通用的第三方改写入口 |
| 原客户端全量接管，透明代理转发未选中的连接 | 可以验证受限场景。需要证明选中流量仍交给原 VPN，未选中的每类流量都能直连。现有代理只覆盖部分新建 TCP/UDP 连接，还有下列反例。暂不开放 |
| 为清单以外的所有地址写直连路由 | 地址路由无法在同一地址上区分应用，也超出现有服务对网段、容量与归属的限制。拒绝改写默认路由、拆分覆盖全网或循环争抢 |
| 第三方提供可直接导入的配置文件 | 可使用已有 OpenVPN / WireGuard 的“默认直连”。这是另一种连接来源，需先断开第三方客户端，不能当作第三方模式通过。真实配置的认证与双出口仍待验 |

### 直接反转现有规则会遇到什么

- **身份不够。** [SourceIndex](../Packages/ExternalFlowWire/Sources/ExternalFlowWire/ApplicationFlow.swift) 只认识计划里列出的身份。未选中的普通程序、清单里应用的新辅助进程、VPN 自身的传输进程和空标识都可能是同一个 unselected。应用升级后签名摘要变化还可能是 unverified。若一律直连，会把本应留在 VPN 的流量送出。保留原路径较保守，却也意味着不能声称其余全部直连。需要独立的身份核实和原 VPN 排除证据。[Apple 来源代码标识](https://developer.apple.com/documentation/networkextension/neflowmetadata/sourceappuniqueidentifier)。
- **同一地址有两种走法。** 假定选中了浏览器和一个网段。两个程序访问网段内地址都应走 VPN。访问同一网段外地址时只有浏览器应走 VPN。按目标地址取补集无法同时满足两种结果。网站未解析、通配符未就绪或地区数据缺失也不能当成“确定没选中”。
- **UDP 首个地址不代表全部地址。** [系统回调](https://developer.apple.com/documentation/networkextension/neappproxyprovider/handlenewudpflow%28_%3Ainitialremoteendpoint%3A%29) 只提供初始目标。放行整个流以后无法再替同一流中的下个目的地址做相反判断。[现有引擎](../Packages/ExternalFlow/Sources/ExternalFlowProvider/ExternalFlowRelayEngine.swift) 只对已接管的流逐目标转发。必须验证两种顺序、无初始地址、QUIC、已绑定接口及切网。
- **容量和降级。** 当前需要临时路由时可同时服务 191 个不同的额外应用目标地址，另有一个预检地址。每批最多 8 个，等待队列最多 128 个。转发上限是 512 条流，地区分流在 448 条时开始让出余量。这些数字分别指地址、请求和流，不能相加。当前地区遇到路由不可用会保留原 VPN，这在“默认直连”下会改变用户预期。不能用调高上限代替覆盖验证。
- **原 VPN 断开。** 若按系统放行选中的连接，原 VPN 一旦消失，系统可能改为直连。项目没有系统级断网保护。候选在原 VPN 失效时须停止宣告“选中的走 VPN”，明确未覆盖情况。不能把已建立连接、未接管协议或代理崩溃期间的流量算作受控。遇到 [enforceRoutes](https://developer.apple.com/documentation/networkextension/nevpnprotocol/enforceroutes)、强制策略或无法解释的选路时拒绝尝试。

### 下一轮如何判定

先在隔离网络、原客户端允许分流且得到现场授权时，用可控目标和已知身份做最小对照。下表均为 **NOT RUN**。按地址族分别记录“与物理基准一致 / 与原 VPN 基准一致 / 未知”，不保存真实地址。两种基准无法区分时不能判通过。

| 检查 | 需要看到的结果 |
| --- | --- |
| 原 VPN 与物理网络基准 | 分别确认 IPv4、IPv6 的实际出口和可达性。没有可用 IPv6 基准时，该族保持未验证 |
| 同一目标、两个应用 | 选中应用仍用原 VPN，另一个经确认的测试应用直连。换新连接重复，TCP 和 UDP 均要有对端证据 |
| 同一应用、两个目标 | 选中网站、网段或地区命中时都保留 VPN，未选中目标才直连。交换 UDP 目标顺序，验证共享地址和 DNS 刷新 |
| 新辅助进程、原客户端重连、地址或流量上限 | 不误转原 VPN 自身或身份不明的流量。不能证明走法时拒绝或暂停，显示原因，不报告全部生效 |
| 关闭、异常退出、睡眠与换网 | 先停候选转发、撤销已确认归属的临时项，再核对原 VPN 的路由、DNS 和出口。剩余项按[恢复流程](adr/ADR-EX-INT-20-clean-up-what-was-left.md)处理 |

两项研究不增加系统权限或新常驻进程。没有新的现场授权、隔离和恢复方案时只执行[离线实验](../Packages/ExternalFlow/Tests/ExternalFlowCoreTests/ExternalCompatibilityTests.swift)。真机结论只适用于实际测试的 macOS、客户端版本和网络组合。
