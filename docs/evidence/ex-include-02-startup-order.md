# EX-INCLUDE-02 · 启动次序与三款 Mac 客户端

2026-12-28 · P2.1 · EX-01/02/03/04/05/07/08、RULE-06/07、T-E01/02/03/04/09/11。基线 `9a8cf43`。本轮查官方能力、核对本机帮助并用合成网络对照。没有对真实 VPN 发出连接或设置命令。

## 结论

建议固定的是**建立连接和新建业务连接的顺序**。先让原 VPN 连稳，再开启需要的分流，最后让目标程序新建连接。两扇窗口可以先后任意打开。先开 VPN Splitter 适合观察连接前的网络，能减少对物理接口的猜测。等待时不能承诺其他程序的流量已受分流控制。

在原 VPN 全量接管的前提下，VPN Splitter 现有的代理只挑选明确需要直连的连接。即使第一个启动，放过的流量仍由系统和原 VPN 决定。[Apple 的路由说明](https://developer.apple.com/documentation/networkextension/routing-your-vpn-network-traffic)和[透明代理说明](https://developer.apple.com/documentation/networkextension/netransparentproxyprovider)都没有提供“后启动的窗口决定默认出口”的保证。原客户端的策略、路由和接口选择都可能影响结果。不要用先后次序推断两个扩展的处理顺序。

## 客户端核对

| 客户端 | 有依据的能力 | 对“默认直连，选中的走 VPN”的影响 |
| --- | --- | --- |
| ExpressVPN | [Mac 图形界面](https://www.expressvpn.com/support/knowledge-hub/split-tunneling-desktop/)可以分别设置指定应用和其他应用。连接时 DNS 查询仍应交给 ExpressVPN。Mac 指南将 IP 条目描述为排除项 | **最先验证按应用。** 指定应用选 Only VPN，All Other Apps 选 Bypass VPN。已有单独设置的其他应用仍有例外，需逐条检查。不会读取或同步 VPN Splitter 的清单。没有证据表明能同样导入网站、IP 或地区的 VPN 包含规则 |
| StrongVPN | [2026-10-21 中文支持说明](https://support.strongtech.org/hc/zh-cn/articles/21046912882331-Windows-macOS-Linux-分流设置-连接-VPN-时直接访问国内网站)称内置分流只在 Android。Mac 的单独脚本对部分中国境内地址做直连例外，连接前后均能执行，切网需重做 | 该脚本方向与默认 VPN 一致，不是按应用指定走 VPN。本轮未下载或运行脚本。若可换连接来源，优先用[官方生成的 WireGuard 配置](https://support.strongtech.org/hc/en-us/articles/360037445193-WireGuard-Alternate-macOS-10-14-App)验证 |
| NordVPN | [官方支持说明](https://support.nordvpn.com/hc/en-us/articles/48351729193745-How-do-I-use-CarPlay-Android-Auto-or-cast-while-connected-to-NordVPN)明确未向 macOS 客户端提供这项分流。[浏览器扩展](https://nordvpn.com/features/split-tunneling/)只覆盖浏览器范围 | 未确认可设置系统按应用包含规则。若能换来源，可验证[官方提供的 OpenVPN 文件和服务凭据](https://support.nordvpn.com/hc/en-us/articles/19924903986961-Manual-connection-setup-with-Tunnelblick-on-macOS)，不能沿用 NordLynx 的能力假设 |

ExpressVPN 进一步核对了 [Mac 版发布记录](https://www.expressvpn.com/support/vpn-setup/release-notes/mac-app/)、[官方命令行文档](https://www.expressvpn.com/support/vpn-setup/app-for-macos-cli/)和 14.2.1 的本机 `expressvpnctl --help`。命令行列出分流总开关以及添加绕过、移除应用规则，没有看到写入 Only VPN 或切换所有其他应用默认动作的受支持参数。图形界面的设置需要用户在原客户端操作。未查询账号、地址、现有规则或 VPN 连接状态。无论哪家，手动配置可获得都不能代替 VPN Splitter 的导入、认证和出口验证。配置文件连接需先断开原客户端。

## 两种次序的离线对照

[SplitProductTests](../../Packages/ExternalCore/Tests/ExternalPreviewTests/SplitProductTests.swift)通过产品开关进入[实际等待逻辑](../../Packages/ExternalCore/Sources/ExternalPreview/SplitSwitch.swift)，使用同一份合成应用和单地址清单。模拟内核、路由服务和扩展。比较下发的完整应用计划与地址集合，未用界面标签作依据。

| 操作 | 观察结果 |
| --- | --- |
| 原 VPN 先连接，随后开默认 VPN | 模拟隧道使用两条 /1，应用计划指定直连和物理接口 9，只有选中的 /32 进入地址集合 |
| 先开默认 VPN 等待，之后再连接原 VPN | 等待时不持有代理会话，路由服务没有开启。把物理接口从 7 改到 9 再接通。使用新的接口 9，两份计划相同，关闭后都没有模拟残留 |
| 原 VPN 连接前或连接后点默认直连 | 两次都没有启动后台会话。对已在运行的默认 VPN 点锁定项也不会替换或停止原会话 |

这只证明当前程序的处理结果。不同客户端或连接协议能否交付同一目标的两个出口，仍须单独验证。

在 macOS 27.2.1 arm64 上执行 `/bin/bash dev.sh external-test`。Debug 和 Release 各执行 ExternalCore 122 项、ExternalPreview 157 项，零失败，各有 1 项界面截图按设计跳过。两个新增启动次序测试均通过。Python 合同检查 19 项通过。[ExternalCompatibilityTests](../../Packages/ExternalFlow/Tests/ExternalFlowCoreTests/ExternalCompatibilityTests.swift) 在 Debug 和 Release 各通过 5 项。Swift 测试按警告即错误编译。本轮只有测试和文档变动，未重新构建完整应用，未安装或激活。

## 最小现场实验，均为 NOT RUN

1. **先验证 ExpressVPN 自带功能。** 取得现场授权，在可恢复的隔离环境记录原设置和两个可区分的出口基准。先保持 VPN Splitter 分流关闭。核对原有例外，确认改变其他应用默认出口符合测试范围。设置测试应用 A 为 Only VPN，其余应用 Bypass VPN，连接成功后再打开 A 和 B。对同一个受控目标建立新连接，预期 A 经 VPN，B 直连。交换角色复测。区分 DNS、IPv4、IPv6 和 TCP、UDP。最后恢复原设置。任何无法区分的结果均记未知。
2. **再验证能否只配置一次。** 候选思路是由原客户端负责“其他应用直连”，只把实际发出转发连接的组件交给它走 VPN。先验证原客户端能否选中该组件、识别其连接并与本项目扩展共存。扩展和主窗口可能是不同的来源。当前代码的替代连接特意限定物理接口，不能直接用来验证走 VPN。不要仅把窗口应用加入 Only VPN 就宣称可用。只有身份、兼容性和出口都能核实时，再按新 ADR 做单个受控目标的实验。否则停在厂商手动设置，不反转清单，不抢默认路由。
3. **保留全量客户端的场景。** 对 StrongVPN、NordVPN 等，固定先观察原网络，再连一款客户端，最后核对物理接口、单隧道、DNS 和两种地址族。只在原客户端允许时对照现有默认 VPN 的直连例外。缺少可控的清单外默认直连能力时，不开放第三方“默认直连”。不把第三方路由脚本与本项目叠加。

原 VPN 断开、重连、睡醒或切网都要重新核对。未覆盖的协议和已建立连接不能推断为受控。强制策略、来源不清、多个隧道、无法还原原设置时停止。只保留脱敏的结果类别，不能为验证关闭系统保护。
