# DIST-01 · 1.3.0 首个公开预览版

2026-12-30 · DIST-01/02、T-U06/07 · [GitHub Pre-release](https://github.com/xiaodou997/VPN-Splitter/releases/tag/v1.3.0) · [构建源码](https://github.com/xiaodou997/VPN-Splitter/tree/c6ead4c4a96996d45aa8481d39c11b457f165321)

## 发布文件

| 项目 | 核对结果 |
| --- | --- |
| 标签 | `v1.3.0` 指向构建提交 `c6ead4c4a96996d45aa8481d39c11b457f165321` |
| 版本 | 主程序和内嵌系统扩展均为 1.3.0（20261230.0630），arm64，最低 macOS 26.0 |
| 安装包 | [VPN-Splitter-1.3.0-arm64.dmg](https://github.com/xiaodou997/VPN-Splitter/releases/download/v1.3.0/VPN-Splitter-1.3.0-arm64.dmg)，15,102,024 字节 |
| 校验文件 | [SHA256SUMS.txt](https://github.com/xiaodou997/VPN-Splitter/releases/download/v1.3.0/SHA256SUMS.txt)，在两个附件所在目录运行 `shasum -a 256 -c SHA256SUMS.txt` |
| DMG SHA-256 | `3aa0bffeb7a12349c05baae134ce9eb440964f6a90ce1a571e9f1d987c9408bc` |

沿用[签名、公证和本机升级记录](ex-flow-22-app-language.md#130-签名版与本机升级)中的安装包。公开副本只调整文件名，字节与附票后的原件一致。许可原文与对应源码见[第三方声明](../../THIRD_PARTY_NOTICES.md)。

## 发布复核

在 macOS 27.2.1（26B131）arm64、Xcode 27.2（27B52）、macOS SDK 27.2、Swift 6.4.2、Apple Clang 21.0.0 环境复核。

- 通过磁盘映像完整性、Developer ID 签名和 DMG 公证票据验证。只读挂载核对内部文件。主程序、扩展与后台路由服务均通过签名验证，团队一致。核对九项包内许可及地区表摘要后卸载映像。
- 发布前核对草稿的目标提交、附件名、大小和 SHA-256。发布后核对远端标签和公开 API 的预发布状态。未登录访问发布页，两个附件均返回 HTTP 200，下载内容与原件逐字节一致，校验文件验证通过。
- 本次仅发布已有构建，未重新编译或签名，未覆盖安装、激活扩展或更改路由与 DNS。干净环境首次安装、新扩展接替、真实服务器、双出口、异常恢复及完整卸载仍待验证。详见[验收状态](../acceptance-status.md)。
