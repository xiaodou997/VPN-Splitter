# EX-UI-07 开关改名与第三方 VPN 兼容性研究

2026-12-27 · S4-04、UX-01/02、EX-01～04、EX-07、T-U02、T-D09、T-E02～05、T-E09/11

源代码起点为 main 的 `b157d13`。测试环境为 macOS 27.2.1、arm64、Xcode 27.2。此次只改产品文案，两个研究问题分别记为 EX-IP6-01 和 EX-INCLUDE-01。

## 界面

按 [ADR-EX-UI-07](../adr/ADR-EX-UI-07-default-path.md)，窗口、菜单栏和 VPN 菜单共用“关闭 / 默认 VPN / 默认直连”。清单提示、帮助、查网站、配置导入和切换时的说明一起更新。

- `SplitProductTests` 核对标签顺序、副标题、保存值与清单的对应关系。使用 VPN 应用时点“默认直连”仍锁定并说明，原会话不变。由配置文件连接时，切换到“默认直连”仍等上一条隧道结束后再启动。
- `SiteQueryTests` 核对关闭时对网站、地区、停用条目和混选规则的说明。
- `ScreenTests` 用合成数据生成 92 张浅色和深色界面图。抽查了带锁的主窗口与“默认直连”菜单栏面板，标题、副标题和提示均可读。这些画面没有使用真实连接。

## EX-IP6-01 / EX-INCLUDE-01

见[分析和后续验证条件](../external-ipv6-and-default-direct.md)。[五项新增实验](../../Packages/ExternalFlow/Tests/ExternalFlowCoreTests/ExternalCompatibilityTests.swift) 只在测试目标中运行。

| 实验 | 得到的结果 | 证据边界 |
| --- | --- | --- |
| IPv6 透明代理规则 | Apple SDK 内存对象可以读回 IPv6 前缀、出站方向和 TCP、UDP 协议 | 没有向系统提交配置 |
| IPv6 地址表示 | 两个不同的 /128 可以有相同的低 32 位。现有网站输入、地址队列和第三方应用转发判断都不能直接用于该 IPv6 目标 | 用文档保留地址，无发包 |
| 同一组 IPv6 目标的不同路径 | 合成路由中，更具体的前缀使两个目标的判断分开，同长度冲突和无匹配均返回未知 | 模型不含系统强制策略，不能作为真实选路 |
| 来源身份 | 未登记应用、新辅助进程、模拟 VPN 传输进程和空标识在现有索引中同为未选中 | 未选中不能单独作为直连授权 |
| 混选规则 | 对同一清单外地址，两个应用需要不同出口。对清单内地址，两者都要求 VPN | 验证所需行为，未实现第三方默认直连 |

## 执行记录

| 项目 | 结果 |
| --- | --- |
| `/bin/bash dev.sh external-test` | 通过。最终文案用同样的 Swift 和 Python 命令重跑，Debug 118 + 140 项通过（含渲染），Release 118 + 139 项通过、跳过渲染 1 项，Python 18 项通过 |
| `/bin/bash dev.sh external-flow-test` | Debug 和 Release 各通过 ExternalFlowWire 13 项、ExternalFlow 102 项，Python 26 项通过 |
| `/bin/bash dev.sh external-execution-test` | Debug 和 Release 各通过 ExternalControl 7 项、ExternalExecution 114 项，Python 26 项通过 |
| `python3 -m unittest discover -s tests/dev -v` | 开发入口合同 17 项通过 |
| `/bin/bash dev.sh external-flow-build --applications --wireguard --openvpn` | 用本机已有 Go 1.27.1，主程序、扩展、路由服务及两种协议未签名编译链接通过。完整构建有 WireGuardKit 闭包捕获、Xcode 传统头文件映射和跳过 App Intents 元数据提取的警告 |

单独复查研究实验用 `swift test --package-path Packages/ExternalFlow -Xswiftc -warnings-as-errors --filter ExternalCompatibilityTests`。离线渲染给 ExternalCore 的 Debug 测试设置 `VPNSPLITTER_SCREENS`，值为当前用户可写的输出目录。

## 权限、恢复和未执行项

未改权限、依赖、数据格式、清单内容或网络执行代码。无需迁移，回退文案后旧版本仍能读取原清单。没有改动用户安装的应用、真实 VPN、路由、DNS、系统扩展或钥匙串。

签名、公证、打包、安装和新版真机切换均为 **NOT RUN**。P0 由用户自行验证。第三方 VPN 的 IPv6 和默认直连仍未开放，双出口、断开重连、压力和异常恢复均没有新增真机证据。
