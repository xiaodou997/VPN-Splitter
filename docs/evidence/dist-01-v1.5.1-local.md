# DIST-01 · VPN Splitter 1.5.1 本机测试包

2027-01-01 · DIST-01/02、EX-03/07、T-U06/07 · 构建提交 `2b2c2b68e732511f5a61687a466554385f9dcec3`。本机交付，未发布 GitHub Release。

## 交付与核对

- 主程序和内嵌扩展从 1.5.0（20270101.0108）升级到 1.5.1（20270101.1256）。覆盖前逐项核对版本、构建号都更高，两个组件一致。包含 VPN 应用、WireGuard、OpenVPN。累计性能、回退和限制见 [PERF-16](perf-16.md)。
- macOS 27.3.1（26C91）、Apple Silicon、Xcode 27.3（27C47）、SDK 27.3、Swift 6.4.4、Go 1.27.1。沿用[锁定的 WireGuard](../../third-party/wireguard-go/build-lock.json) 和 [OpenVPN](../../third-party/openvpn/build-lock.json) 依赖。核对 65 个工程源文件、桥接补丁、两种协议入口、两种语言、地区数据和 9 项许可。
- 用 `external-flow-build --applications --wireguard --openvpn --sign` 构建。主程序、系统扩展和后台服务均为 arm64，最低 macOS 26.0，Developer ID 签名通过。核对时间戳、权限、授权文件和团队一致性。应用公证后附票，再用 `product-dmg.py` 制作签名映像。应用 ZIP 和 DMG 两次 Apple 公证都返回 Accepted，均核对送审摘要和无问题报告，应用和映像均已附票并验证。
- 最终 `VPN-Splitter-1.5.1-arm64.dmg` 为 14,933,261 字节。SHA-256 为 `af8144121d3e7c5d6b2f2290b02a487084467a740ac6f542cdf1c693477575ed`。只读挂载，核对映像内应用、安装副本和公证产物的 21 个文件完全一致。安装后再次通过严格签名与票据验证。系统评估显示 Notarized Developer ID，并报告已有安全策略覆盖。未修改安全设置，默认 Gatekeeper 环境待验。
- 版本变更后重跑三组离线回归。Debug、Release 各通过 19 项消息、129 项代理、210 项预览、126 项核心、7 项控制和 116 项执行测试，Python 分别通过 26、24、28 项。构建仍有 WireGuardKit 捕获、旧头文件映射和 App Intents 元数据警告。

## 本机安装与尚未验证的范围

经现场授权，在公证后用应用的关闭菜单停止分流。确认路由记录和自动恢复请求均已清除后正常退出。整包交换安装，保留旧版备份。打开新版后核对进程和开关，分流处于关闭状态。关闭前、安装前与打开后的规则文件一致，原 VPN 主路由摘要保持一致。

刚打开时 macOS 仍启用 1.5.0 扩展。21:06 本机只读复查，系统列出 1.5.1（20270101.1256）扩展为 activated enabled。安装流程未主动请求扩展接替、开启分流或连接 VPN。后台服务接替、实际出口、macOS 26.x、干净安装和长稳仍待验。回退前先关闭分流、导出清单并退出，再恢复已验证的旧版整包。卸载请按[使用指南](../user-guide.md#恢复升级和卸载)移除系统组件。
