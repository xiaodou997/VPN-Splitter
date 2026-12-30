# EX-FLOW-22 本地构建与无签名应用的选择

2026-12-30 · Accepted · RULE-06/07、EX-08、T-U03/05、T-E10。补充 [EX-FLOW-19](ADR-EX-FLOW-19-application-identity.md)。

1. 应用选择器允许用户明确选择没有 Apple 开发者认证的本地构建。仍需系统提供真实的[签名标识](https://developer.apple.com/documentation/networkextension/neflowmetadata/sourceappsigningidentifier)和[代码目录哈希](https://developer.apple.com/documentation/networkextension/neflowmetadata/sourceappuniqueidentifier)。用 Security.framework 核实代码完整性。对于只有链接器自动签名、没有资源封印的主程序，只核验可执行代码，界面说明不核验开发者和包内资源。包内资源与封印不符时，仅对明确的资源错误允许另行核验主程序，包括元数据和代码页。界面单列「资源异常」，说明文件可能已改动，必须单独明确确认。主程序签名损坏、未知错误、同一标识的多份本地安装、越界链接、命令行和自身不走这条路径。
2. 只将当前主程序加入清单，不自动枚举组件。同一份代码的副本不能区分。用户确认后，在已有应用偏好域按方案、规则、标识保存本次构建的确认摘要（含方案、行 UUID 和核验类别），不保存路径、原始哈希、证书或原始配置，不导出。卸载清除此偏好域。保存和开启都重新检查。多份安装、主程序变化或核验类别变化不继承确认。只有资源变化而主程序与核验类别相同，无法仅凭主程序哈希区分。已记录的开发者变化仍须移除后重新添加。
3. 代理继续同时匹配标识和 20 字节代码目录哈希。配置文件的系统按应用模式只传入系统能核实的精确 cdhash 要求，无法表达时拒绝。按 [Apple 对 matchTools 的说明](https://developer.apple.com/documentation/networkextension/neapprule/matchtools)，默认直连且只选择应用、由系统分配时，应用启动的工具也可能被系统送入 VPN。确认时明确说明，不能将此行为当作透明代理按主程序匹配。没有签名和哈希、只有有效包标识的 .app 可明确保存为停用规则，不能据名称、路径或 Info.plist 放行。启用时仍需通过检查。未修改应用包、系统信任设置、扩展协议或网络权限。
4. 通过合成应用验证选择、授权、拒绝与更新。实际 macOS 流元数据、系统按应用匹配、双出口和停止恢复另行验证。回退前先停用本地应用规则，旧版无法核实这些应用。
