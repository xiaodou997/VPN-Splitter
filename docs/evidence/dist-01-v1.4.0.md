# DIST-01 · VPN Splitter 1.4.0

2026-12-30 · DIST-01/02、EX-UI-11、T-U02/03、T-U06/07 · [GitHub Release](https://github.com/xiaodou997/VPN-Splitter/releases/tag/v1.4.0) · [构建源码](https://github.com/xiaodou997/VPN-Splitter/tree/5f75834aca33be777bf611e9f8dd8ca2d824dff0)

## 交付物

| 项目 | 核对结果 |
| --- | --- |
| 标签 | `v1.4.0` 指向 `5f75834aca33be777bf611e9f8dd8ca2d824dff0`，发布时为 GitHub Latest |
| 版本 | 主程序与内嵌系统扩展均为 1.4.0（20261230.0942），arm64，最低 macOS 26.0 |
| DMG | [VPN-Splitter-1.4.0-arm64.dmg](https://github.com/xiaodou997/VPN-Splitter/releases/download/v1.4.0/VPN-Splitter-1.4.0-arm64.dmg)，15,063,482 字节 |
| SHA-256 | `6999a0b36c5bb60b940055acd47d16c34e0826cb3a026fb162ab8a02dbcc0e25` |
| 校验文件 | [SHA256SUMS.txt](https://github.com/xiaodou997/VPN-Splitter/releases/download/v1.4.0/SHA256SUMS.txt)，与 DMG 放在同一目录后运行 `shasum -a 256 -c SHA256SUMS.txt` |

## 构建与发布检查

环境为 macOS 27.2.1（26B131）Apple Silicon、Xcode 27.2（27B52）、macOS SDK 27.2、Swift 6.4.2、Apple Clang 21、Go 1.27.1。依赖沿用 [WireGuard 锁](../../third-party/wireguard-go/build-lock.json)与 [OpenVPN 锁](../../third-party/openvpn/build-lock.json)，包含 WireGuardKit `2fec12a6e1f6`、wireguard-go `ecfc5a8d5446`、OpenVPN 3 Core 3.11.9、Asio 1.36.0 和 OpenSSL 3.5.10。许可、补丁和对应源码见[第三方声明](../../THIRD_PARTY_NOTICES.md)。

1. [源码与离线回归](ex-ui-11-rule-policy.md)通过。主程序与扩展的 52、13 个源码入口和仓库内 840 份受管文件均已核对。Debug、Release 各 ExternalPreview 199 项、ExternalCore 122 项及 Python 24 项通过。测试含合成窗口点击和浅深色截图。
2. 使用 `external-flow-build --applications --wireguard --openvpn --sign` 生成 Developer ID 版本。核对主程序、扩展及后台路由服务的签名、团队、标识，检查授权文件、架构、两种语言、地区数据和九项许可。用 `product-dmg.py` 生成签名 DMG，只读挂载后核对映像内应用的 20 个文件与构建产物一致。
3. Apple 公证 Accepted。核对提交编号、送审 SHA-256 和无问题报告。应用、安装副本和 DMG 均已附票并验证。系统评估报告 Notarized Developer ID，同时报告已有安全策略覆盖。未更改安全策略，干净环境 Gatekeeper 测试仍为 NOT RUN。
4. 升级前确认旧版分流关闭，正常退出，无活动路由标记或登录恢复请求。核实主程序与内嵌扩展的版本号、构建号都高于 1.3.0（20261230.0630）。整包交换安装，保留旧版以便回退。安装后核对签名、票据和 21 个文件。打开安装版，核对版本、策略列、分流关闭及清单摘要不变。原 VPN 主路由摘要未变。
5. 发布前后均核对两份附件的大小及摘要。发布后复核标签目标、Latest 标记和公开页面。未登录下载两个附件均返回 HTTP 200，与本机原件逐字节一致。公开副本的 SHA-256、签名、映像完整性和公证票据验证通过。

## 未验收的范围

系统仍启用 1.3.0 扩展。没有请求接替扩展或开启分流。实际 DNS、IPv4 和 IPv6 出口、后台服务和扩展接替、WireGuard 与 OpenVPN 真实服务器、断线和异常恢复、全新安装及完整卸载均为 NOT RUN。网络功能仍处于预览阶段，S0–S5 门槛不变。

升级或回退前先停止会话、导出规则并退出。旧版不一定能读取新格式。需要卸载时先在「设置 → 高级 → 卸载」移除系统组件，再移除应用。详见[使用指南](../user-guide.md#恢复升级和卸载)。
