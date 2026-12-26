# MG-IP6-01 · 用配置文件连接时处理 IPv6

2026-12-26 · MG-IP6-01、FAIL-02、RULE-06、T-D09 · 决策见 [ADR-MG-IP6-01](../adr/ADR-MG-IP6-01-ipv6-in-a-connection.md)

环境：macOS 27.2、arm64、Xcode 27.2、Swift 6.4.2。没有签名、安装、激活扩展或改动系统网络。

| 项目 | 状态 |
| --- | --- |
| 源码：清单、网站查询、系统设置、当场拒绝、两种协议的数据通道、界面说明 | 已完成 |
| App 与扩展用苹果 SDK 编译链接，unsigned | PASS（`external-flow-build --applications --wireguard --openvpn`） |
| 真实的 OpenVPN 核心，对本机 127.0.0.1 上的测试服务端收发 IPv6 | PASS |
| 真实的 WireGuard 数据通道（Swift、C、Go 队列）收发 IPv6，加密引擎是替身 | PASS |
| 真实的查询代码和 Network 框架，对本机 127.0.0.1 上的合成 DNS 查 IPv6 地址 | PASS |
| 仓库离线测试 | PASS，见下表 |
| 签名、安装、真机连接、真实服务器、双出口、真实 IPv6 网络 | NOT RUN |

离线测试证明交给系统的 IPv6 地址和路由正确，拒绝应答的格式和校验和正确。macOS 是否照此选路、程序收到拒绝后是否马上改用 IPv4，要在真机上确认。

## 覆盖的情况

| 内容 | 位置 |
| --- | --- |
| IPv6 地址的读写与系统一致，网段比较 | `IPv6Tests` |
| 三种走法的 IPv6 路由；VPN 有没有 IPv6 都进隧道；没有网站时设置不变 | `OpenVPNPlanAssemblyTests`、`PacketTunnelSettingsFactoryTests`（真实苹果对象）、两个会话测试 |
| TCP、UDP、ping 的拒绝应答，含序号和校验和；重置、ICMP 错误、多播、分片和损坏的包不应答 | `ManagedIPv6GateTests` |
| VPN 能带的范围：WireGuard 文件的地址和 AllowedIPs，OpenVPN 服务器分配的地址和路由、默认路由、`block-ipv6` | `ManagedWireGuardInputTests`、`test_engine.py` |
| 重连后服务器才给 IPv6：地址、范围和网站状态一起更新 | `test_session.py` |
| MTU 小于 1280 时不处理，换到正常网络后恢复 | 两个会话测试 |
| 只有 IPv6 的网站：VPN 支持时可用，不支持时标为不能走 VPN | `ManagedTrafficRulesTests`、两个会话测试 |
| 同时查 A 和 AAAA；其中一种没有应答时继续重问 | `ManagedDNSMessageTests`、`test_site_lookup.py` |
| 导入说明：MTU 太小、只有 IPv6 的服务器节点 | `ManagedConnectionTests` |

运行方式：

```bash
/bin/bash dev.sh provider-runtime-test
/bin/bash dev.sh packet-flow-test
/bin/bash dev.sh openvpn-test
```

## 离线测试

包测试在 Debug 和 Release 下各跑一次，警告按错误处理。

| 入口 | 结果 |
| --- | --- |
| PolicyCore | 85 项通过 |
| ProviderConfiguration，准入合同 `tests/provider` | 171 + 23 项通过 |
| ManagedSettings，合同 `tests/managed` | 53 + 7 + 7 项通过 |
| ExternalCore，合同 `tests/external` | 209 + 29 项通过，另有 1 项跳过 |
| `provider-runtime-test` | 14 项通过，其中 WireGuard 会话 25 个场景 |
| `packet-flow-test` | 14 项通过，其中数据通道 20 个场景 |
| `openvpn-test` | 20/20，其中会话 37 个场景 |
| AppCore，合同 `tests/localdev` | 212 + 66 项通过 |
| ProviderSession | 19 + 31 项通过 |
| WireGuardSupport | 29 项通过 |
| ExternalFlow、ExternalFlowWire、ExternalExecution、ExternalControl | 84 + 9 + 107 + 43 项通过 |
| `tests/wireguard`、`external_flow`、`external_helper`、`external_execution`、`s0`、`s1`、`dev` | 通过；`wireguard` 跳过 2 项，`s0`、`s1` 各跳过 1 项 |

过程中发现并修正：

- 邻居发现这类本地 IPv6 包原先会先判断 VPN 能不能带，默认路由下会被送进 VPN。改为先丢弃本地和多播地址。
- `packet-flow-lock.json` 里四个自有文件的哈希随本次改动更新，第三方源码的哈希没有变。
- 两个测试本身不稳定，和 IPv6 无关，已修正。
  - `ProviderSession` 在没有改动过的代码上，Release 重复 30 次失败 7 次。测试只让出固定次数的调度，回调有时还没到。给它 20 毫秒后，重复 60 次都通过，说明回调没有丢。修正后又重复 40 次，都通过。
  - `testMutableFoundationInputsCannotChangeCheckedSnapshot` 单独重复 25 次失败 21 次。它重新生成一份清单来比较，而两次生成的键顺序可能不同。改为和改动前保存的字节比较，之后 25 次都通过。

## 只能在真机确认

操作步骤见 [Mac 测试单 · 连接 VPN 配置文件](../mac-test-vpn-file.md)第 13～15 项。

- 在支持 IPv6 的网络上，走 VPN 的内容不再显示原来的 IPv6 出口。
- VPN 不支持 IPv6 时，网页没有明显变慢。
- 本地打印机、共享文件夹等通过 IPv6 访问的设备照常能用。
- 选中的应用走 VPN 时，系统把它们的 IPv6 也交给隧道。
- 断开后 IPv6 路由和地址都撤销。
