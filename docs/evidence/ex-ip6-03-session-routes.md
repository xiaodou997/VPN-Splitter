# EX-IP6-03 · 地区、网站、IPv6 地址和停止恢复

2026-12-28 · P1 · EX-02/03/07、RULE-02/03/04、T-D09、T-E03/09/11 · [决定](../adr/ADR-EX-IP6-03-session-routes.md)

基线为 main 的 `1616e44`。开发环境为 macOS 27.2.1 arm64、Xcode 27.2。本轮只有代码、合成测试和未签名编译证据。现场双出口、系统授权、网络变化和实际恢复均为 **NOT RUN**。

## 怎样使用

只在含本次改动的签名版上试。先关掉分流，在「设置 → 高级」打开“试用 IPv6 分流”，再选「VPN 应用 → 默认 VPN」。地区和网站沿用“不走 VPN”的清单。手填 IPv6 地址和网段在 IP 类别。只在本次运行中试用，不随登录恢复。关闭试用后如有启用的手填 IPv6 条目，需要先关掉这些条目，才能开启原来的 IPv4 分流或用配置文件连接。

## 三项各自的范围

| 项目 | 实现 | 仍有的限制 |
| --- | --- | --- |
| 地区 | 扩展先查随包的 DB-IP 数据，IPv6 取高 64 位。和网站、网段取并集 | 按目标服务器所在地判断，对可接管的新连接生效。应用身份规则仍只分流 IPv4 |
| 网站和 IP | 支持普通网站、通配符、仅返回 AAAA 的网站和手填公网 IPv6 地址或 /64～/128。普通网站每分钟重新查询，通配符等相应规则确认后才把新的 AAAA 回给程序 | 没有可接管的路径时可能保持原走法。缓存、加密 DNS、共享地址和已建立的连接仍有限制。只按网站名称不能分开共享同一地址的服务 |
| 恢复 | 动态规则留在内存。重载清单、关闭、睡眠、路径失效或租期结束时撤销会话。撤回地址时取消旧的 IPv6 转发，防止已开的 UDP 链路继续复用。已有 IPv4 服务按原回执和恢复标记处理 | 不创建、删除或接管系统里的 IPv6 路由，不处理其他软件留下的行。未证明系统在真实崩溃后完成全部清理 |

## 复核点

- [应用内的会话表](../../Packages/ExternalCore/Sources/ExternalPreview/IPv6SessionRoutes.swift)按代次与版本确认。普通网站最多 32 个，每个最多 8 个 IPv6 地址。通配符最多 16 个，每次最多提供 4 个地址，最多保留 128 个地址。手填最多启用 64 条。去重后控制消息的 IPv6 表最多 448 条，整条消息仍限 65,536 字节。没有扩大后台服务、恢复文件或 C 层的 IPv4 路由容量。
- [控制协议](../../Packages/ExternalFlowWire/Sources/ExternalFlowWire/ApplicationFlow.swift)用独立的双栈配置键，系统偏好只存会话编号。初始授权限 15 秒，收到合法请求后租期 10 秒。旧版、过期租约、乱序、版本回退、错误回执均不授予新权限。控制消息中不带网站名，导出摘要不含目的地址或密钥。
- [扩展匹配](../../Packages/ExternalFlow/Sources/ExternalFlowProvider/ExternalIPv6Relay.swift)与[实际转发](../../Packages/ExternalFlow/Sources/ExternalFlowProvider/ExternalFlowRelayEngine.swift)分开。扩展独立检查接口身份、网段、系统 DNS 和每个匹配目标的普通与限定接口源地址选择。原选路必须指向该隧道，物理接口必须有可用源地址。跳过本应用、自行绑定网卡、DNS、本地和保留地址。交给代理后限定物理接口，失败不向原路径重放。代理没有收到的流不在试用范围。UDP 同一套接字只有首次被接管时才有机会逐目标处理。
- 无法核对双栈网络、扩展不支持新协议或一半停止时，停止双栈会话。仅选手填 IPv6 时不为这些地址申请任何 IPv4 路由。代理配置关闭后停用并保留，卸载沿用原有清理步骤。试用没有新权限、持久化文件或依赖。原来只开网站时无需代理授权，开启试用后需要网络扩展和代理配置许可。
- 新类型 `IP-CIDR6` 仍保存到 `lists.json`，旧版无法读取。回退前用新版移除这些条目并关闭分流，不手动改文件。单独停用条目可以恢复 IPv4 模式，但不足以回退旧版本。

## 测试中发现并修复

1. 清单删掉一个地址后再次加入，旧的确认集合可能仍包含它。现在确认必须同时属于这一代和当前表版本。旧请求不能唤醒新一代的通配符查询。
2. 会话已经更换后，旧消息不应停止新的转发。扩展只在已核对的续租中发现路径失效时按当前代次结束。非法、过期或旧会话请求都不能延长租约。
3. 合成的通配符测试从 DNS 报文进出检查，确认新的 AAAA 地址等到扩展回执后才返回，同名 IPv4 仍通过原路由服务处理，停止后撤销域名登记。

## 离线验证记录

| 检查 | 结果 |
| --- | --- |
| ExternalCore 和 ExternalPreview，Swift 警告作错误处理 | 最终 Debug、Release 各执行 122 + 151 项，其中渲染 1 项按设计跳过，零失败。Release 另重跑 IPv6SessionTests 和 WildcardSplitTests 共 13 项通过 |
| 界面 | Debug 设置 VPNSPLITTER_SCREENS，以合成数据渲染 100 张图，抽查试用开关、IPv6 网段和地区页。后续增加一项通配符测试，产品界面代码不变 |
| external-flow-test | Debug 和 Release 各通过 ExternalFlowWire 13 项、ExternalFlow 104 项，Python 26 项通过 |
| external-execution-test | Debug 和 Release 各通过 ExternalControl 7 项、ExternalExecution 114 项，Python 26 项通过 |
| tests/external、tests/dev | 最终分别通过 19 和 17 项。曾与另一个 SwiftPM 进程重叠，dump-package 等待锁超过 30 秒。等目录释放后串行重跑通过，没有删除锁或放宽超时 |
| external-flow-build --applications --wireguard --openvpn | Go 1.27.1 与本机缓存，未签名编译链接通过。WireGuardKit 闭包捕获、Xcode 传统头文件映射和跳过 App Intents 元数据提取仍有警告 |

[IPv6SessionTests](../../Packages/ExternalCore/Tests/ExternalPreviewTests/IPv6SessionTests.swift) 覆盖只选一个 IPv6 地址、地区混合仅 AAAA 网站、重启试用状态、换清单、休眠、异常清理和重试。[RegionFlowTests](../../Packages/ExternalFlow/Tests/ExternalFlowCoreTests/RegionFlowTests.swift) 覆盖前缀边界、特殊地址、DNS、接口绑定、流身份、路径不允许、版本回退、过期和错误会话。在测试中接口、转发资格和控制端口是替身。签名、公证、安装、真实扩展接收 IPv6 流、系统配置访问、对端入站记录和实际恢复仍需[真机测试单 12a～12f](../mac-test-sites.md)。
