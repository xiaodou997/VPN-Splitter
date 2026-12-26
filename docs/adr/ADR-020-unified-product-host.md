# ADR-020 统一试用版的主程序、身份和会话边界

> 2026-12-26：这套 Helper、它的构建入口和界面已随 [界面 3.0](ADR-EX-UI-05-three-questions-one-page.md) 移除，本页只作为当时的记录。现在的后台服务是 VPNRouteService。

2026-12-21 · **Proposed，待验证** · S4-04、P-02/05/06、SEC-01～03、REL-01/02、T-E10、T-U01/02/04/07

配套[产品统一与整合实施计划](../product-integration-plan.md)。沿用[单主程序架构](../architecture.md)、[新版窗口](ADR-EX-UI-01-consumer-window.md)和[External 优先顺序](ADR-EX-INT-01-external-first.md)。现有签名、协议、授权和数据格式继续有效。采纳本提案前须补齐下列验证结果。

## 2026-12-21 验证进展

[P0/P1](../evidence/s4-04-unified-rules.md) 仅落地控制版中的双向规则编辑和无密钥草稿隔离。每个 WireGuard 结构草稿以 UUID 绑定独立的规则文件，保留 External 原格式。主程序与服务的身份和授权均未调整。临时包已核查两个组件的目录布局，旧客户端隔离与实际授权仍待 P2，以下采纳条件继续开放。

## 为什么要先验证身份

当前 Helper 的身份检查（已移除）只接受签名匹配的 ExternalControl。WireGuard 的 [XPC](../../Packages/ProviderConfiguration/Sources/ProviderConfiguration/ManagedAuthenticatedXPC.swift)、[主程序私有钥匙串](../../Packages/ProviderConfiguration/Sources/ProviderConfiguration/ManagedAppKeychain.swift)和 [Packet Tunnel 标识](../../apps/macos/Config/Base.xcconfig)依赖另一组身份。改显示名或复制内嵌程序无法满足这些约束。

2026-12-21 对本机 12 月 18 日的两份既有 Release 做了只读检查。控制版与 Helper 为 Developer ID Application，WireGuard 联调版与扩展为 Apple Development。四个组件分别通过 `codesign --verify --strict`。两个主程序与 Helper 的 Team 相同。用 helper-build.py（已移除） 的 `requirement(APP_ID, team)` 生成调用方要求，再以 `codesign --verify --strict -R` 分别核对，控制版满足，WireGuard 联调版不满足。此项只验证磁盘签名，未注册服务、建立 XPC、打开钥匙串或激活扩展。

## 方案与取舍

| 方案 | 收益 | 代价与判定 |
| --- | --- | --- |
| 以现有 Managed 主程序身份承载新版 UI，重新构建配套 Helper | 保留现有扩展命名、App Group 和私有凭据访问范围的可能性 | **优先验证**。需要证明新 Helper 能拒绝旧联调宿主，包括同 Team、同 ID 的旧构建。只检查 Team 与 ID 不够 |
| 为产品分配独立身份 | 与旧联调入口隔离 | 首选方案无法安全隔离时评估。需要配套描述文件、扩展和服务标识。原私有凭据可能无法复用，须提供显式重新导入和返回旧版的办法 |
| 延用 ExternalControl 身份接入 Managed | 可沿用现有 Helper 调用方 ID | 仍要改变扩展、服务和凭据绑定，还要验证旧控制版与新服务的隔离，暂不优先 |

统一界面可先独立实现。产品构建只选择一组经过验证的身份。保持[协议 v2 的版本隔离](ADR-EX-INT-06-protocol-v2.md)，不让 Helper 同时接受两套旧客户端。若服务代际、签名要求或凭据所有权需要调整，先在此记录具体方案和升级路径，再改实现。

## 候选设计

1. 从 ExternalPreview 提取共享 SwiftUI 视图。产品仅保留一个 App 入口和一个退出处理流程，开发预览注入只读能力。PolicyCore 保持纯逻辑，Helper 不链接 UI、凭据存储或 WireGuard 引擎。
2. 主程序统一管理当前选择、进行中的操作及停止顺序。External 复用认证 Helper，Managed 复用 [ManagedAppWorkflow](../../Packages/ProviderConfiguration/Sources/ProviderConfiguration/ManagedNativeApp.swift) 和 [Provider 会话](ADR-WG-INT-10-provider-runtime.md)。每条路径仍独立复核权限、配置和当前网络。单窗口的按钮禁用无法覆盖旧进程、重启或崩溃，启动前还须检查实际会话与恢复状态。
3. 规则按连接方式和方案隔离。界面共用选择器与解释，持久化分别沿用已有约束。新增的 WireGuard 规则草稿须独立版本化，绑定所选配置和发布版本。原结构草稿、普通导出、Helper 和扩展共享组均不得接收私钥。正式材料仅经原有私有钥匙串及认证交付路径处理。

## 采纳条件与回退

- [ ] 同一源码版本构建的主程序、Helper、Packet Tunnel 能分别验签，核对描述文件、实际 entitlement、服务名、App Group、构建号和运行时身份。明确开发签名和发行签名各自的结果。
- [ ] 隔离现场验证正确客户端可通信，旧联调版、旧控制版、错误身份、协议错配、未批准或撤销授权均不能取得新写权限。用合成配置验证旧凭据的可读性或明确的重新导入流程。
- [ ] 旧服务已注册、旧会话未结束、恢复未确认、升级中断均有无损处理路径。验证新旧整包切换，不拼装来自两个版本的组件。

任何一项未通过都保留现有控制版作为试用入口，继续离线界面与逻辑工作。不得扩大钥匙串访问、放宽调用方要求、绕过系统批准或清空用户数据。Flow 的产品化和 WireGuard 按应用选路另行决策。

## P2 集成验证方案（2026-12-21，限内部候选）

[统一宿主的开发构建、静态验签和离线回归](../evidence/s4-04-unified-runtime.md)已通过。真实授权、运行时旧客户端隔离和系统恢复仍待验收，决策保留 Proposed。

采用第一种方案做可撤回的集成验证，保留原应用和 Packet Tunnel 的标识、App Group、授权范围及正式凭据存储。仅显式集成构建编入运行入口。App 与扩展的 Info.plist 由签名封存 `VPNUnifiedHost=P2Trial（试用）或 P2Review（仅核查）`，双方平台代码要求增加该条件。集成 Helper 使用不同的签名标识，要求客户端为精确 Managed ID、同 Team、有该签名字段并符合原有运行时检查。仍使用既有 v2 服务名和日志锁，防止同机注册两套可写服务。若旧服务仍在，应由旧版先停止、核查、注销，不能让新版代管旧服务或放宽要求。外部控制版、开发预览和原 provider-build 入口继续独立。

候选只在用户显式选择原配置并确认后，才将通过范围检查的原始材料与启用的 IPv4 目标交给原有保存事务。已发布版本绑定连接 UUID、方案工作区 revision，交付前核对实际结构及规则归档。运行授权始终来自当前系统选择和一次性 XPC 交付。保存、检查、连接分开确认，所有步骤串行，停止、睡眠和取消使旧回调失效。恢复或其他会话状态不明时不允许接管。连接前保存仅用于停止后比对的本地网络摘要，原始路由和 DNS 仅在内存。引擎仅向本次已认证连接提供单对端是否发生过握手，禁止导出 UAPI、密钥、目标、报文或原始时间。

未经隔离现场验证前不切换试用入口，不安装、批准或启动候选，不将签名或合成实验升级为真机结果。回退先停止会话并验证恢复，再由原版本注销对应服务，保留凭据、规则、锁和恢复记录。
