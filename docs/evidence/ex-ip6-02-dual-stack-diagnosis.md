# EX-IP6-02 · 查网站时分别看 IPv4 和 IPv6

2026-12-28 · P1 第一步 · S2/S4、EX-01、DIAG-01/03、UX-05、T-D09、T-U03 · [决定](../adr/ADR-EX-IP6-02-dual-stack-diagnosis.md)

起点为 main 的 `9e308a2`。在 macOS 27.2.1 arm64、Xcode 27.2 上检查。用 VPN 应用时执行仍只覆盖 IPv4。这次把 IPv6 加到诊断中，未启用第三方 IPv6 转发。

## 实现和边界

- 首页和菜单栏使用同一个查询。输入网站时，系统解析器分别查 IPv4 和 IPv6。输入地址只看该地址，支持带方括号的 IPv6 网址。每类最多检查 32 个不同地址。总共最多 4 项阻塞工作并行，一次查询最多等待约 10 秒。一边超时、缺少记录或失败，保留另一边查到的结果。系统解析已经开始后可能晚于超时结束，过期结果丢弃。
- 通过 UDP 套接字的源地址选择和网卡归属判断每个地址的系统路径，不向目标发送数据。IPv6 用完整地址和接口作用域，接口归属有歧义或变化时保留未知。某个 IPv6 地址走隧道不证明该隧道属于特定客户端。两种地址族走法不一致时单独提醒。应用和地区代理可能继续改变走法，IPv4 地区规则的预期与原始系统选路分别显示。
- 只有在现有 VPN 应用会话提供明确的网络接口和隧道接口、目标都在 2000::/3 且系统都选中该隧道时，才额外只读检查物理接口有没有可选的 IPv6 源地址。不会因此发出连接或允许转发。没有合适的会话、结果截断或目标不符时不比较。
- IPv4、IPv6、DNS 和系统代理的配置变化通知独立于分流会话。网络切换、唤醒、分流状态或清单变化时提醒重新查询。结果只描述查询时的观察，不持续监控每条内核路由。关闭窗口后不保留结果。
- IPv6 字面地址没有“加到清单”入口。只有 IPv6 结果的网站也不会从这里添加。系统 DNS 返回结果受缓存、VPN 和已有通配符规则影响，未返回 IPv6 并不证明网站本身没有 IPv6。

## 已执行

| 项目 | 结果 |
| --- | --- |
| ExternalCore / ExternalPreview，Swift 警告作错误处理 | Debug 122 + 144 项通过。Release 122 + 143 项通过，跳过界面渲染 1 项 |
| 本机系统接口 | 使用数字回环地址通过系统解析器读回 IPv4、IPv6，IPv6 的 ::1 选出 lo0。未向公网发包 |
| 合成数据 | 双栈相反走法、仅一类地址、系统代理、超时、无路径、接口歧义、不同地址共用低 32 位、作用域、检测结果截断、切网作废、晚到的结果和物理接口比较均有用例 |
| 界面 | Debug 离线生成 94 张浅色和深色界面图。首轮发现结果列表高度为零，修正后复查双栈结果、菜单栏和单侧无记录画面 |
| `external-flow-test`、`external-execution-test` | Debug 和 Release 各通过 ExternalFlowWire 13 项、ExternalFlow 102 项、ExternalControl 7 项、ExternalExecution 114 项 |
| Python 合同 | external 19 项、external_flow 26 项、external_execution 26 项通过 |
| `/bin/bash dev.sh external-flow-build --applications --wireguard --openvpn` | 用本机 Go 1.27.1 和缓存完整编译链接通过，未签名。仍有 WireGuardKit 闭包捕获、Xcode 传统头文件映射和 App Intents 元数据提取警告 |

重跑用 `/bin/bash dev.sh external-test`。需要界面图时，给 ExternalCore 的 Debug 测试设置 `VPNSPLITTER_SCREENS` 为可写目录。上述测试不需要启动真实 VPN。

## 未执行、权限和恢复

未签名、公证、安装、激活扩展或更改系统设置。第三方 VPN 的公网 IPv6 选路、物理网卡对照、真实 DNS、睡醒切网、TCP/UDP 双出口及回滚为 **NOT RUN**。真机检查见[网站与 IP 测试单 11m～11p](../mac-test-sites.md)。

不增加权限、依赖、系统保存项或卸载步骤。失败时只丢弃本次查询，正在用的分流不变。没有新增路由、强制策略变更或 DNS 设置。退回旧版无需迁移清单。[下一步验证](../external-ipv6-and-default-direct.md)限单个已核实应用的新连接，需现场授权、隔离环境与恢复办法。
