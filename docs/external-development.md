# 第三方 VPN：External 开发入口

按应用直连的正式入口是 [VPN Splitter](evidence/ex-flow-11-single-product.md)，应用包内含后台服务和扩展。开发使用 `external-flow-build --applications --sign` 及现有签名参数，生成 VPN Splitter.app。使用 `python3 -B tools/external/product-dmg.py --app "$APP" --identity "$IDENTITY"` 构建签名 DMG。脚本不自动提交公证、安装、注册或授权。

要在同一个应用里连接 WireGuard，构建时再加 `--wireguard`。需要 Go，首次另加 `--fetch` 下载固定版本的引擎并核对哈希。签名描述文件须允许 packet-tunnel，缺少权限或引擎时构建失败，不产出安装包。见 [WG-INT-12](evidence/wg-int-12-wireguard-product.md)。

再加 `--openvpn` 编入 OpenVPN。首次先运行 `/bin/bash dev.sh openvpn-engine-build --fetch`，下载固定版本并核对哈希，之后使用本机缓存。见 [OV-INT-01](evidence/ov-int-01-openvpn-product.md)。

以下是开发和历史子系统说明。external-run 仍只提供预览和本机编辑，网站与 IPv4 地址直连的独立实现见[原路由 Helper](external-helper.md)。不并行运行两个版本。

## 更新和运行

在原项目目录执行：

```bash
git pull --ff-only
/bin/bash dev.sh external-test
/bin/bash dev.sh external-run
```

`external-test` 是合成/离线回归，不运行本机网络采集。`external-run` 编译并打开 ExternalPreview.app，只用本机 ad-hoc 标识，不需要 Apple Development 证书、VPN 扩展授权或 Go。仍需现有 macOS 26+、Apple Silicon、Xcode/Swift 与 Python 开发环境；不会安装工具或下载依赖。只编译不打开时使用 `dev.sh external-build`。

构建目录为 `.local/external/build.*`，失败查看该次 build.log 的首个错误；不要清空缓存、锁或原配置。代码不改 WireGuard，已有 WG 构建证据不会因此失效。不需要执行 `provider-build --sign`。

## 页面操作

开发预览可在“网站与 IP”中添加目标或批量导入。点击左侧网络卡片检查当前 VPN，更多菜单中的“诊断与监测”可查看当前路由形态、只读 IPv4 预览和手动连续监测。自动检测在开发预览默认关闭，可在设置中切换。快照最多保留 30 秒，不能用作写入授权。

本机方案含域名时，开发预览只显示其中的字面 IPv4 项。签名控制版在本次开启前由辅助服务重新采集并解析域名，核对其实际 IPv4 目标。多出口、多个隧道、未知形态或目标冲突继续拒绝。恢复页只按原审计流程处理当前工具记录，不恢复全局路由表。

[只读识别 ADR](adr/ADR-EX-INT-01-external-first.md) · [开发版窗口 ADR](adr/ADR-EX-UI-01-consumer-window.md) · [正式版窗口 ADR](adr/ADR-EX-UI-02-one-list-one-switch.md) · [路线图](roadmap.md)
