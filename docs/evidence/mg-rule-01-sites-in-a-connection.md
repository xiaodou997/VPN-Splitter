# MG-RULE-01 · 用配置文件连接时按网站分流

2026-12-25 · MG-RULE-01、RULE-01～04、DNS-01～05 · 决策见 [ADR-MG-RULE-01](../adr/ADR-MG-RULE-01-sites-in-a-connection.md)

环境：macOS 27.2、arm64、Xcode 27.2、Swift 6.4.2。没有签名、安装、激活扩展或改动系统网络。

| 项目 | 状态 |
| --- | --- |
| 源码：清单、交付、扩展内查询、更新路由、界面状态，两种协议 | 已完成 |
| App 与扩展用苹果 SDK 编译链接，unsigned | PASS（`external-flow-build --applications --wireguard --openvpn`） |
| 真实的查询代码和 Network 框架，对本机 127.0.0.1 上的合成 DNS | PASS |
| 仓库离线测试 | PASS，见下表 |
| 界面离线渲染 | 已查看清单、空清单、说明和帮助（浅色），清单另看了深色 |
| 签名、安装、真机连接、真实服务器、双出口、真实 DNS | NOT RUN |

会话测试里的系统、网络、引擎和网站查询是替身。它证明交给系统的路由和 DNS 设置正确，不证明 macOS 上的实际出口。经隧道网卡发出查询（`virtualInterface`）只确认了接口存在并能编译，要在真机上确认。

## 覆盖的情况

| 编号 | 内容 | 位置 |
| --- | --- | --- |
| RULE-01、T-W03 | 两种走法的路由；网站和 IP 混用；同一地址只加一次；手写 IP 冲突仍拒绝 | `ManagedTrafficRulesTests`、`test_runtime_host.py`、`test_session.py` |
| T-D01、T-D02 | 只把清单里的网站交给 VPN 的 DNS；默认走 VPN 时全部交给它；DNS 服务器自身走 VPN | `Packages/ManagedSettings`、两个会话测试 |
| T-D04 | 地址更新只换路由，不重启引擎，不显示重新连接；旧地址保留 10 分钟；查不到时不变 | `NameAnswersTests`、两个会话测试 |
| T-D05（部分） | CNAME 链、NXDOMAIN、拒绝应答、不应答、丢包重问、伪造和损坏的应答。不按 TTL 更新 | `ManagedDNSMessageTests`、`test_site_lookup.py` |
| T-D10、T-D12 | 地址属于服务器、网关、本机、本地网段、保留地址、fake-ip 或正在使用的 DNS 时，只有这一项不生效 | `ManagedTrafficRulesTests`、`test_runtime_host.py` |
| 启动和停止 | 没有 VPN 的 DNS 时先查地址再连接；什么都不能走 VPN 时说明原因；等待时能立刻停止 | 两个会话测试 |
| 换网络 | 新网络占用某个网站的地址时，只有它停用；重连期间的新地址等会话恢复后再用 | 两个会话测试 |
| 交付 | 没有网站的清单字节不变；新格式的伪造、重复、超限和旧格式混用都拒绝 | `ManagedTrafficRulesTests` |
| 界面 | 每个网站显示正在查、走 VPN、不能用或查不到；最多 32 个；断开后清空 | `ManagedConnectionTests`、`SplitProductTests`、`ScreenTests` |

运行方式：

```bash
/bin/bash dev.sh provider-runtime-test
/bin/bash dev.sh openvpn-test
```

## 离线测试

包测试在 Debug 和 Release 下各跑一次，警告按错误处理。

| 入口 | 结果 |
| --- | --- |
| PolicyCore | 82 项通过 |
| ProviderConfiguration，准入合同 `tests/provider` | 164 + 23 项通过 |
| `tools/managed/test.sh`（ManagedSettings 与合同） | 51 + 5 + 7 项通过 |
| ExternalCore，合同 `tests/external` | 209 + 29 项通过 |
| `provider-runtime-test` | 14 项通过，其中 WireGuard 会话 21 个场景 |
| `openvpn-test` | 19/19，其中会话 32 个场景 |
| `test`（AppCore 与 LocalDev） | 212 + 66 项通过 |
| `external-flow-test`、`external-helper-test`、`external-execution-test`、`engine-test`、`tests/packet_flow`、`tests/s0`、`tests/s1`、`tests/dev` | 通过 |

过程中发现并修正：

- 第一次完整编译失败。苹果 SDK 里 `Network` 和 `PolicyCore` 都有 `IPv4Address`，测试替身没有这个重名，离线测试发现不了。
- 启动时正在等网站地址的话，点断开要多等几秒。现在立刻停止，并有测试。
- OpenVPN 会话测试在高负载下失败一次。原因是引擎替身用并发队列发事件，顺序会颠倒。真实引擎只从一个线程发，替身已改成相同的顺序。
- `packet-flow-lock.json` 里自有文件 `ManagedWireGuardNativeInput.swift` 的哈希随本次改动更新，第三方源码的哈希没有变。

## 只能在真机确认

操作步骤见 [Mac 测试单 · 连接 VPN 配置文件](../mac-test-vpn-file.md)第 5、9～12 项。

- 扩展的查询确实从隧道发出，VPN 的 DNS 能回答。
- 系统只把清单里的网站交给 VPN 的 DNS，断开后恢复。
- 每分钟换路由时，已经打开的连接是否中断。经常换地址的大型网站最容易看出来。
- 两种走法的实际出口，以及换 Wi-Fi 和睡眠之后是否仍然正确。
