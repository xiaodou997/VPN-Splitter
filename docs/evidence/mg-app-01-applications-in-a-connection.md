# MG-APP-01 用配置文件连接时，应用和网站、IP 一起选

2026-12-26 · 决策见 [ADR-MG-APP-01](../adr/ADR-MG-APP-01-applications-in-a-connection.md) · RULE-06/07、EX-02、UX-02、T-E09、T-D04

## 完成了什么

用 OpenVPN 或 WireGuard 时，原来的两处限制都去掉了：

- **全局 VPN 可以单独排除某个应用。** 在“不走 VPN 的应用”里打开它，它直接连接，其他都走 VPN。
- **局部 VPN 可以同时选应用、网站和 IP。** 打开另一类时不再询问，也不再关掉原来那一类。
- **改应用不用重新连接**，几秒内自己换好，VPN 不断开。网站和 IP 的改动仍要点“重新连接”。
- 每个应用下面写着实际情况：“正在直接连接”“正在走 VPN”“等它联网”，或“没有生效”和它现在走哪里。

权限影响：没有新的系统权限，不需要后台服务，不写路由。第一次打开应用时，macOS 会问一次“添加代理配置”；用 VPN 应用分流时已经允许过的，不会再问。没有新增保存在系统里的东西，卸载不用改。

失败与恢复：应用部分没有启动时 VPN 照常工作，首页和清单都写明没有生效，2 秒到 60 秒之间反复再试。应用意外退出后，扩展 10 秒内停止代理。隧道停止时代理也停止。

## 离线验证（本机，macOS 27.2，arm64）

| 检查 | 结果 |
| --- | --- |
| ExternalCore，Debug 和 Release，警告按错误处理 | 各 243 项通过，界面图用例单独运行通过，看过浅色和深色 |
| ExternalFlow 92 项、ExternalFlowWire 9 项、ProviderConfiguration 182 项、PolicyCore 88 项、ProviderSession 19 项 | 通过 |
| `tests/provider_runtime`（WireGuard 会话 29 个场景）、`tests/openvpn`（OpenVPN 会话 40 个场景） | 通过；`tests/openvpn` 里 19 项需要编好的引擎，NOT RUN |
| `tests/packet_flow`、`tests/provider`、`tests/managed`、`tests/external`、`tests/external_flow`、`tests/external_execution`、`tests/dev` | 通过 |
| `./dev.sh external-flow-build --applications --wireguard --openvpn`（unsigned） | 编译通过，没有警告 |

专门增加的测试：

- **往哪里走：** 全局时 IPv4 和 IPv6 都从物理网络出去；局部时送进隧道，本地网络、VPN 服务器和配置不允许的地址留在外面，IPv6 当场拒绝；没有隧道时一律拒绝，不会悄悄直接出去。
- **物理网络由隧道告诉代理：** 两种协议的会话都核对连接后、没有网络时、换网络后和结束时各说了什么。
- **随连接开始和结束：** 断开、VPN 自己断开、退出应用时，都等应用部分先结束。
- **改清单：** 应用改了自己换用；其他项目改了不重启应用部分；一个应用都没有时不启动代理。
- **失败：** 会好的反复再试，第一次不打扰；要用户处理的只说一次，不重复弹系统窗口。

测试中发现并改正：应用部分比主流程先结束时，连接会一直停在“正在断开”。

## 真机：NOT RUN

以下只能在真机上确认，测试项是 [VPN 配置文件测试单](../mac-test-vpn-file.md)的第 20～25 项：

- 透明代理和自己的隧道能不能同时运行。
- 局部时，代理的连接能不能用系统接口进入隧道。**如果不能，撤回局部混选，恢复原来的说明；全局排除应用不受影响。**
- 被排除的应用换网络、睡眠唤醒后能不能继续直接连接。
