# RULE-GEO-01 按国家或地区分流

2026-12-27 · 决策见 [ADR-RULE-GEO-01](../adr/ADR-RULE-GEO-01-regions.md) · RULE-01/02、EX-02、UX-02、T-E09、T-D04

## 完成了什么

- **清单里多了一类“地区”。** 点“添加地区”，可以搜索，一次选多个国家或地区。常用的 14 个在最前面。
- **对所有应用生效，三种 VPN 都能用。** 全局 VPN 里选中的地区直接连接；局部 VPN 里只有选中的地区走 VPN。用 VPN 应用时只有全局，和其他类型一样。
- **能和应用、网站、IP 一起选**，命中任何一项就算选中。
- **改地区不用重新连接**，几秒内自己换好。每个地区下面写着实际情况。
- **查网站走哪条路**会列出地址所在的地区，并计入地区的影响。
- 数据随应用打包，约 5 MB，2026 年 12 月版。应用不联网更新，也不向任何人发送要查的地址。

权限影响：没有新的系统权限，没有新增保存在系统里的东西，卸载不用改。用 VPN 应用时，直连路由仍由原来的后台服务逐个地址添加和撤销，规则和上限不变。

失败与恢复：给不出直连路由、或同时直连的地址超过 191 个时，那一个连接改走原来的 VPN，不断开。这个版本没有数据时不能添加，已有的项目写明没有生效。其他情况和 [MG-APP-01](mg-app-01-applications-in-a-connection.md) 相同。

## 数据核对

| 检查 | 结果 |
| --- | --- |
| 解压后的 CSV 的 SHA-1 | 和 DB-IP 页面上写的一致 |
| 转换后的表和 CSV 逐段对照，2,133,242 个地址 | 没有错误；454 个小于 /64 的 IPv6 细分按设计归到第一个地址 |
| 构建出来的扩展里的 `regions.bin` | SHA-256 和 `third-party/dbip/build-lock.json` 登记的一致 |
| 查一次表 | Release 约 0.1 微秒，Debug 约 2 微秒 |

## 离线验证（本机，macOS 27.2，arm64）

| 检查 | 结果 |
| --- | --- |
| ExternalCore，Debug 和 Release，警告按错误处理 | 各 247 项通过，界面图用例单独运行通过，看过浅色和深色 |
| ExternalFlow 97 项、ExternalFlowWire 13 项，Debug 和 Release | 通过 |
| ProviderConfiguration 183 项、ManagedSettings 62 项、PolicyCore 88 项、ProviderSession 31 项 | 通过 |
| `tests/provider_runtime`（WireGuard 会话 31 个场景）、`tests/openvpn`（OpenVPN 会话 42 个场景） | 通过；`tests/openvpn` 里 19 项需要编好的引擎，NOT RUN |
| `tests/packet_flow`、`tests/provider`、`tests/managed`、`tests/external`、`tests/external_flow`、`tests/external_execution`、`tests/dev` | 通过 |
| `./dev.sh external-flow-build --applications --wireguard --openvpn`（unsigned） | 编译通过，没有警告 |
| `./dev.sh external-build`（预览版） | 编译通过 |

专门增加的测试：

- **表：** 相同的输入得到相同的字节；有空缺、重叠、写错的代码都拒绝；被改动的表在构建时拒绝，读到损坏的文件时扩展也拒绝。
- **不接管的连接：** 自己的连接、自己指定了网卡的连接、已经直连的地址、DNS 和本地地址。
- **一个 UDP 连接联系几个地区：** 其他地区的那部分照原来的路走。
- **隧道不接管任何地址：** 两种协议的会话在局部只选地区时，都只有一条指向示例地址的路由。
- **应用：** 只选地区、地区和应用一起选、改地区不重新连接、配置文件只允许一部分地址时拒绝、数据里没有的地区不开启。

测试中发现并改正：

- 清单有四类以后，标签上的文字被挤成省略号。
- 局部同时选了应用和网站时，“查网站走哪条路”把清单里的网站答成“看由哪个应用打开”。这是 MG-APP-01 留下的。现在写“走 VPN”。

## 真机：NOT RUN

测试项是[网站与 IP 测试单](../mac-test-sites.md)的第 11g～11i 项，和 [VPN 配置文件测试单](../mac-test-vpn-file.md)的第 26～29 项。以下只能在真机上确认：

- 局部时，代理的连接能不能用系统接口进入隧道。和 MG-APP-01 是同一个问题；**如果不能，局部的地区也要撤回，全局不受影响。**
- 用 VPN 应用时，VPN 应用自己的连接有没有被误接管。
- 日常浏览时，191 个地址的上限够不够用。
