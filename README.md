<img align="right" src="apps/macos/App/Assets.xcassets/AppIcon.appiconset/icon_128x128.png" width="88" alt="VPN Splitter 猫头鹰图标">

# VPN Splitter

在 Mac 上决定哪些应用和网站走 VPN，哪些直接连接。可以继续用已有的 VPN 应用，也可以导入 WireGuard 或 OpenVPN 配置。项目不提供 VPN 服务器、账号或订阅。

[![最新版本](https://img.shields.io/github/v/release/xiaodou997/VPN-Splitter?label=release)](https://github.com/xiaodou997/VPN-Splitter/releases)
[![1.4.0 DMG 下载次数](https://img.shields.io/github/downloads/xiaodou997/VPN-Splitter/v1.4.0/VPN-Splitter-1.4.0-arm64.dmg?label=DMG%20downloads&displayAssetName=false)](https://github.com/xiaodou997/VPN-Splitter/releases/tag/v1.4.0)
[![MIT](https://img.shields.io/github/license/xiaodou997/VPN-Splitter)](LICENSE)

**macOS 26.0+ · Apple Silicon · 简体中文 / English · 网络功能处于预览阶段**

[![下载 1.4.0 DMG，适用于 Apple Silicon](https://img.shields.io/badge/Download%20DMG-Apple%20Silicon-18794e?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/xiaodou997/VPN-Splitter/releases/download/v1.4.0/VPN-Splitter-1.4.0-arm64.dmg)

[1.4.0 发布说明 / Release notes](https://github.com/xiaodou997/VPN-Splitter/releases/tag/v1.4.0) · [SHA-256 校验文件](https://github.com/xiaodou997/VPN-Splitter/releases/download/v1.4.0/SHA256SUMS.txt) · [安装步骤](#安装与升级)

[使用指南](docs/user-guide.md) · [验证进度](docs/acceptance-status.md) · [从源码构建](docs/development.md) · [参与贡献](CONTRIBUTING.md) · [安全反馈](SECURITY.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/rules-dark.png">
  <img src="docs/images/rules-light.png" width="860" alt="VPN Splitter 主窗口，第一行让 GitHub 走 VPN，第二行让 Google Chrome 直连">
</picture>

*界面示例由离屏测试生成。连接状态、规则和匹配次数均为模拟数据。*

## 安装与升级

1. 下载 [VPN Splitter 1.4.0 for Mac](https://github.com/xiaodou997/VPN-Splitter/releases/download/v1.4.0/VPN-Splitter-1.4.0-arm64.dmg)。构建号为 `20261230.0942`，已通过 Developer ID 签名和 Apple 公证。
2. 打开 DMG，将 VPN Splitter 拖入「应用程序」，从那里启动。升级前请先停止分流并退出旧版。
3. 选择连接来源和规则，点「开启」时按系统提示批准所需组件。详见[安装与权限](docs/user-guide.md#安装与权限)。

<details>
<summary>如何校验下载的 DMG</summary>

将 [SHA256SUMS.txt](https://github.com/xiaodou997/VPN-Splitter/releases/download/v1.4.0/SHA256SUMS.txt) 和安装包保存在同一目录，保留原文件名。在该目录打开终端运行以下命令。

```sh
shasum -a 256 -c SHA256SUMS.txt
```

应显示 `VPN-Splitter-1.4.0-arm64.dmg: OK`。校验失败时请勿安装，先从[发布页](https://github.com/xiaodou997/VPN-Splitter/releases/tag/v1.4.0)重新下载。

</details>

**验证范围**　[本机从 1.3.0 升级](docs/evidence/dist-01-v1.4.0.md)后原有规则保留，分流关闭。系统当时仍启用 1.3.0 扩展。新版扩展接替、真实双出口和异常恢复仍待验证。

想先看界面或试写规则，可以[运行开发预览](#从源码预览)。预览使用独立数据目录，不能开启分流。

## 选择连接方式

同一时间只使用一种来源。已有 VPN 可以从第一行开始。

| 来源 | 如何开始 | 未匹配的连接 | 关闭顶部总开关后 |
| --- | --- | --- | --- |
| VPN 应用 | 先在原客户端连接，再选择「日常分流」 | 跟随原 VPN | 只停止分流，原客户端继续运行 |
| WireGuard | 拖入 `.conf` | 由方案和配置允许的范围决定 | 断开本应用建立的连接 |
| OpenVPN | 拖入 `.ovpn`，按提示补齐证书或账号 | 同上 | 断开本应用建立的连接 |

已有[第三方 VPN 的应用、网站和 IP 分流样本](docs/evidence/real-test-2026-12-26.md)。结果只适用于当时的版本与环境。两种配置文件连接均已接入源码，仍需在 Mac 上用真实服务器验证。

## 规则顺序如何影响连接

在「添加规则」里选应用、域名或 IP、国家和地区中的一类。新规则排在末尾。**从上到下，第一条匹配的已启用规则生效。**

在「策略」列点「直连」或「代理」即可启用规则。「代理」表示走 VPN。点「关闭」仅停用这一行，保留原位置，继续匹配后续规则。双击名称编辑，点窗口底部的「撤销规则修改」恢复上一步。

以上图前两行为例，让 Chrome 平时直连，访问 GitHub 时仍用原 VPN。

| 顺序 | 条件 | 预期走法 |
| --- | --- | --- |
| 1 | `*.github.com` | 走 VPN，包含根域和所有子域，适用于所有应用 |
| 2 | Google Chrome | 直连 |
| 末行 | 都没有匹配 | 跟随原 VPN |

按 **⌘T** 试算 Chrome 访问 `api.github.com`，结果应为第一行「走 VPN」。若把 Chrome 移到最上面，它访问这个域名时也会先命中「直连」。混合规则依赖新连接可识别的信息，实际结果要用受控目标核对。**⌘K** 可查系统 DNS 和选路，无法证明公网出口。

## 使用前请留意

- 「VPN 应用」默认只处理 IPv4，IPv6 分流需单独开启。应用不提供系统级 Kill Switch，隧道断开后流量可能直连。
- 常规网站规则按解析地址分流，共享 IP 可能影响其他网站。加密 DNS、不可见的域名和复用连接会限制匹配。详见[规则和诊断](docs/user-guide.md)。
- WireGuard 密钥放在本机钥匙串。OpenVPN 的账号、密码和私钥存入应用私有文件，同一用户下的其他进程和备份可能读取。请先阅读[数据与权限说明](SECURITY.md)。
- 卸载时先用「设置 → 高级 → 卸载」，再移除应用。仅把应用拖到废纸篓可能留下系统配置。

## 从源码预览

需要 Apple Silicon Mac、macOS 26+、完整 Xcode 和 macOS SDK 26+、Swift 6+、Python 3.9+。以下命令不需要 Go、开发者证书或 VPN 凭据。

```sh
git clone https://github.com/xiaodou997/VPN-Splitter.git
cd VPN-Splitter
/bin/bash dev.sh doctor
/bin/bash dev.sh external-run
```

只编译用 `external-build`，离线回归用 `external-test`。三个来源的构建、签名条件和其他测试见[开发指南](docs/development.md)。设计目标和验收门槛见[路线图](docs/roadmap.md)。

## 开源许可

项目自有代码及文档采用 [MIT 许可证](LICENSE)。[第三方组件与数据声明](THIRD_PARTY_NOTICES.md)列出各项许可、源码和改动。应用内可在「设置 → 通用 → 关于 → 开源许可」查看随包声明。

[IP Geolocation by DB-IP](https://db-ip.com) · [IP to Country Lite 转换说明](third-party/dbip/README.md) · [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)
