# EX-FLOW-06 · Chrome 应用直连试用

2026-12-21 · S4-04 P3 · 起点 `448707c` · RULE-06/07、T-E09、T-U03/05 · [应用身份范围](../adr/ADR-EX-FLOW-06-browser-trial.md)

## 给试用者

构建号 `20261221.1343` 已确认会在启动时崩溃，请停止使用。完成公证、安装后再用 **VPN Splitter · 应用直连验证** 的[启动修复版](#启动修复) `20261223.0510` 进行下列验证。控制版构建号 6 保留原有网站与 IP 功能，只能保存应用选择。两者共享方案，不能同时运行。在允许测试、有独立恢复方式的隔离环境里操作。请先保存浏览器工作，避免使用依赖当前 VPN 的远程控制连接。

1. **先做对照。** 完全退出旧版 VPN Splitter。保留原来的 VPN 客户端和保护设置。连接原 VPN 后，在 Chrome 和 Firefox 分别访问同一 IPv4 查询页，确认两者均显示已知的 VPN 出口。可使用 [ipify 的 IPv4 查询页](https://api.ipify.org/)，访问时该服务会看到你的出口 IP。也可使用自己的查询页。若两者原本就不同，先停止测试。
2. **只选 Chrome。** 打开应用直连验证版，选「我在用其他 VPN 应用」→「应用」→「新建 Chrome 试用方案」。这会创建或选用一套只开 Chrome 的方案，保留原有方案。若已显示 Chrome 直连，可直接点「核对应用」。其余规则不要开启。
3. **确认后再开启。** 看清处理范围，确认已具备隔离及独立恢复条件。点「允许网络扩展」，按 macOS 提示批准，再点「确认开启应用直连」。拒绝、要求重启、提示有旧配置或无法确认网络时先停在该步。
4. **比较新连接。** 彻底退出并重新打开两款浏览器，分别访问同一查询页。预期 Chrome 显示已知的本机直连出口，Firefox 保持原来的 VPN 出口。仅有地址不同或应用命中次数增加，仍不能单独证明直连。
5. **停止后核对。** 点「关闭应用直连」，等应用确认代理配置已清理，再用两款浏览器分别重新建立连接。预期两者恢复原 VPN 出口。若提示清理待确认，使用「帮助与恢复 → 恢复检查」，保留记录，不重复开启或手动删除网络设置。若网页打不开，不要为此关闭原 VPN 的强制保护。回到控制版使用网站直连前，请退出验证版并选回原来的方案。

反馈只需说明卡在哪一步、是否有命中或失败、Chrome 是否直连、Firefox 是否保持 VPN、停止后是否恢复。请勿提供 IP、账号、配置、密钥或完整网络截图。此过程验证浏览器体验，严格验收还需要在同一受控公网 IP 和端口分别建立 TCP、UDP 对照。

## 启动修复

2026-12-23 · S4-04 P3 · 起点 `9dc5f7c` · T-U03/05

- **旧版启动失败。** 用户反馈打开即退出。macOS 27.2.1 上同一构建的 4 份崩溃记录均指向主线程栈保护区，另有 1 份卡死采样。匹配 dSYM 显示窗口和场景更新反复嵌套，最终在 `ExternalPreviewApp.swift` 的导航菜单创建快捷键时耗尽栈。此前离屏测试只加载视图，遗漏了 App 场景与菜单栏之间的更新。
- **复现和修复。** 在隔离的 SwiftUI App 宿主中使用空方案和采集替身。旧版 `MenuBarExtra` 反复回写已经为真的 `isInserted`，每次都触发 `@Published` 通知，达到测试保护上限 36 次后中止。[偏好模型](../../Packages/ExternalCore/Sources/ExternalPreview/ConsumerExperience.swift)现在先比较新旧值，仅在变化时通知和保存。保留原有默认值、偏好键和快捷键。未改变扩展、网络权限、规则格式或恢复机制。
- **回归通过。** [菜单栏回写测试](../../Packages/ExternalCore/Tests/ExternalPreviewTests/ConsumerExperienceTests.swift)在修改前失败，修改后通过。Swift Debug 与 Release 各 175 项通过（ExternalCore 102、ExternalPreview 15、ExternalFlow 49、ExternalFlowWire 9），Python 六组 114 项通过。隔离宿主分别以显示、隐藏菜单栏启动，来回切换并使用导航菜单，主窗口保持可见。构建和离线命令沿用 [EX-FLOW-05](ex-flow-05-application-session.md#构建与检查)。
- **签名构建与真机开窗通过。** 开发目录中的 `20261223.0510` 主程序和扩展通过 Developer ID 验签。直接运行包内二进制时进程存活，但未检测到正常大小的可见窗口。随后使用 `NSWorkspace` 打开完整签名应用两次，分别每秒检查 15 次和 8 次，均检测到属于该进程的 980 × 660 主窗口。检查后结束测试进程，未验证交互式退出。今后交给用户之前要通过完整应用包启动检查。
- **发布单独核验。** 新归档 SHA-256 为 `1fbc16c08548d1f8e559fb8c42a107eda8edb214b1c8c5362ae3e15c61758c63`，包内 12 个文件与签名构建一致。旧版公证记录仅对应旧归档。升级时先退出两款应用并确认无待清理会话，验票后备份和替换整包，失败保留原件。未申请扩展授权、修改路由或 DNS、启动代理或验证应用出口与停止恢复。

## 初版开发记录

- [本机解析](../../Packages/ExternalCore/Sources/ExternalPreview/ExternalApplicationCatalog.swift)核验当前 Chrome 程序与内置 Google Chrome Helper 的精确位置、版本、团队及代码身份。只认当前生效的 Framework 版本，保留在同一安装包中的其他版本不会被同时纳入。其他厂商、Chrome 测试渠道、更新器、渲染器和 WebKit 共用进程没有获得这一映射。
- [V2 会话](../../Packages/ExternalFlowWire/Sources/ExternalFlowWire/ApplicationFlow.swift)将内置助手作为从属身份。扩展先验证真实来源，再按主规则执行。未识别或签名不符的程序不会继承该规则。持久化规则保持原格式，未增加新权限。升级时先用发起版本清理旧会话，无法确认归属时停止。
- [应用页](../../Packages/ExternalCore/Sources/ExternalPreview/ExternalProfilesPanel.swift)提供单独方案入口。创建与选中方案不更改网络。授权前先检查当前路径和应用，再次开启时仍检查。不主动访问公网查询服务。
- 只读本机检查通过。已用当前源码检查 Chrome、Firefox、Safari 的签名，进一步用实际 Chrome 与当前助手构建单条规则并解析绑定。两次间隔约 2 秒的只读网络采集均能识别支持的 VPN 路径，核对结果一致。未向测试目标发包，未启动浏览器或扩展。实际系统流量中的来源元数据能否匹配仍须现场确认。
- Swift Debug 与 Release 各 174 项通过（ExternalCore 102、ExternalPreview 14、ExternalFlow 49、ExternalFlowWire 9）。Python 六组离线合同共 114 项通过。构建与复测步骤沿用 [EX-FLOW-05](ex-flow-05-application-session.md#构建与检查)。本次应用目标使用 TrialV2 / ReviewV2。离屏宿主在 832 × 570 和 980 × 660 检查创建、列表、授权、开启确认及运行页。界面检查使用合成会话，没有启动签名应用。
- 新版 arm64 主程序和扩展均已用 Developer ID Application 重新构建，签名、时间戳、Hardened Runtime、团队、权限和描述文件核验通过。归档仅含完整应用。解包后再次验签，与原始包逐文件一致。Xcode 保留旧式头文件映射、AppIntents 元数据提取及跳过已签名程序 strip 的既有提示。

## 初版系统与发布

公证归档 SHA-256 为 `c6e80a003797b7b9f33543b1a89eee56bde3ccb9d381fd277e1df53481d7fc42`。用户授权提交 Apple 公证，通过后放入「应用程序」。用户自行完成认证。未保存账户或密码到项目。

| 2026-12-21 验证项 | 结果 |
| --- | --- |
| Apple 公证 | USER_REPORTED Accepted，提交 ID `ab74078b-eb66-48c3-89c4-fd89c151e40f`。本机安装后 `xcrun stapler validate` 复核通过 |
| 安装和签名 | PASS。安装位置为 `/Applications/VPN-Splitter-FlowProbe.app`，显示名「VPN Splitter · 应用直连验证」。主程序与唯一内嵌的系统扩展均为 `20261221.1343`、TrialV2。已检查同团队身份、签名、权限、描述文件和严格验签，两个可执行文件均与提交归档逐字节相同 |
| 系统评估 | `spctl` 返回 accepted、Notarized Developer ID，同时报告 `override=security disabled`。保留本机既有系统设置，未验证默认 Gatekeeper 环境 |
| 未执行 | 未代用户启动试用版、申请或批准扩展、开启分流、验证公网出口或停止恢复。保留构建号 6 和用户规则。回退须先在验证版停止并确认清理，再退出并切回原控制版和原方案 |
