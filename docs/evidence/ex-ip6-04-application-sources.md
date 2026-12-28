# EX-IP6-04 · VPN 应用的 IPv6 按应用分流

2026-12-28 · P1 · EX-02/03/07、RULE-05/06/07、T-D09、T-E02/03/09/11 · [设计决定](../adr/ADR-EX-IP6-04-application-sources.md)

起点为 main 的 `b05f3a2`。该版有地区、网站与 IP 分流试用代码。本次增加来源应用，要求主程序和网络扩展一起更新。保留原始清单与 IPv4 默认行为。P2 [默认直连](../external-ipv6-and-default-direct.md)仅规划，点锁定的选项不会中断当前会话。

## 本次核对的路径

1. 先关分流，在「设置 → 高级」打开“试用 IPv6 分流”，选择「VPN 应用 → 默认 VPN」。可只选应用或与地区、网站、IP 混选。只选应用时，临时 IPv6 地址表为空也要等扩展确认。只观察应用且没有其他目的地规则时，不能因为打开试用就取得直连授权。
2. [来源和目标判断](../../Packages/ExternalFlow/Sources/ExternalFlowProvider/ExternalIPv6Relay.swift)复用本次核实的主程序与组件身份。已获准的应用优先计数。仅观察、未选中或身份变化的组件仍可独立命中适用于所有应用的地区、网站和 IP，不能从应用规则获得直连权限。
3. [代理](../../Packages/ExternalFlow/Sources/ExternalFlowProvider/ExternalFlowRelayEngine.swift)只处理可核实的公网 IPv6 新 TCP、UDP 流。双栈试用拿不到首个数字地址时不接管。已接管的 IPv6 UDP 每个新目标再核对一次，初始未接管的套接字无法补判。已建立连接、任意协议、所有第三方客户端和仅 IPv6 网络不在保证范围。原 VPN 需允许分流，勿选择原 VPN 自身。不能仅凭接口名称通用识别原 VPN 全部进程。
4. [双栈回执](../../Packages/ExternalFlowWire/Sources/ExternalFlowWire/ApplicationFlow.swift)逐组件确认匹配次数，应用行与高级诊断单独显示 IPv6，避免把一次 IPv4 回应当成 IPv6 成功。回执缺项、数量不对或超过总命中次数均拒绝。没有新增持久化数据、权限或依赖。DualV2 仅用于本次显式试用。旧配置仍可清理，IPv4 与配置文件连接的配置键不变。
5. 关闭、重启或试用失效时结束相应会话。原有安全撤回流程和系统 IPv6 路由保持不变。退回上一个版本前关闭分流，退回不认识 IP-CIDR6 的版本前还要先移除手填的 IPv6 条目。

## 验证范围

[会话测试](../../Packages/ExternalCore/Tests/ExternalPreviewTests/IPv6SessionTests.swift)用临时目录、模拟网络和模拟代理检查单应用开启、只观察、旧扩展回应、关闭试用及组件统计清空。[匹配测试](../../Packages/ExternalFlow/Tests/ExternalFlowCoreTests/RegionFlowTests.swift)用合成组件、地区表、网络端点和替代路径检查，覆盖同一地址的不同来源、签名变化、组件与地区重合、不同 UDP 目标的判定、网卡绑定、DNS、特殊地址和回执校验。没有模拟真实对端的出口。

## 离线结果

macOS 27.2.1 arm64，Xcode 27.2。Swift 包的 Debug 和 Release 测试均按警告即错误执行。

| 检查 | 结果 |
| --- | --- |
| `dev.sh external-test` | 每个配置 ExternalCore 122 项、ExternalPreview 155 项，零失败，其中界面渲染 1 项按设计跳过。Python 19 项通过 |
| `dev.sh external-flow-test` | 每个配置 ExternalFlowWire 13 项、ExternalFlow 106 项通过，Python 26 项通过 |
| `dev.sh external-execution-test` | 每个配置 ExternalControl 7 项、ExternalExecution 114 项通过，Python 26 项通过。路由适配器使用模拟内核 |
| `python3 -m unittest discover -s tests/dev -v` | 17 项通过 |
| 界面渲染 | 单独运行 ScreenTests 生成 102 张合成截图。全量渲染时 AppKit 给出两条 NSTableView 重入警告，测试未失败。核对后修正应用页提示和诊断的计数名称，重新渲染 IPv6 相关的 8 张浅色、深色图，通过 |
| `dev.sh external-flow-build --applications --wireguard --openvpn` | 用 Go 1.27.1 与本机缓存，完整未签名编译链接通过。仍有 WireGuardKit 闭包捕获、Xcode 传统头文件映射和跳过 App Intents 元数据提取警告 |

现场验证为 **NOT RUN**。未签名、公证、安装或激活，未改变原 VPN、路由、DNS 或系统权限。[真机测试单 12a～12j](../mac-test-sites.md)需核实签名扩展能否读取所需接口和 DNS 信息、第三方兼容性、同目标双应用、真实 TCP 和 UDP 出口、组件更新及异常退出后的恢复。没有这些证据，P1 保持试用，S4 验收未关闭。
