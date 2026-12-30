# 第三方 VPN：External 开发入口

「设置 → 通用」直接选择简体中文或 English。添加应用时可确认本地构建的主程序，完全无签名时仅可保存停用规则。见[应用与语言设置](evidence/ex-flow-22-app-language.md)。

主窗口使用[三段策略选择器](adr/ADR-EX-UI-11-rule-policy.md)，菜单栏显示只读标签。岔路图保留在[规则测试](evidence/ex-ui-09-fork-window.md)里。同步构建主程序和扩展后，有序代理才可提供逐行计数。老扩展没有这一字段时不显示模拟值。

当前首页已经改为[有序规则与两态开关](evidence/rule-order-01-unified-rules.md)。使用 VPN 应用时末行固定跟随原 VPN。有序代理没有真机出口证据。下文原「默认 VPN」表示日常分流方案。

用 VPN 应用时默认处理「默认 VPN」的 IPv4 例外。在「设置 → 高级」可显式开启 IPv6 试用，支持[地区、网站和 IP](adr/ADR-EX-IP6-03-session-routes.md)及[按应用选择](adr/ADR-EX-IP6-04-application-sources.md)，仅本次运行有效，未真机验证。[查网站](evidence/ex-ip6-02-dual-stack-diagnosis.md)已能分开观察 IPv4 和 IPv6。「VPN 应用」未匹配时固定跟随原 VPN。带直连网站的混合方案默认启用[网页域名识别](adr/ADR-EX-FLOW-21-web-dual.md)，可与 IPv6 试用一起用。[IPv6 与默认直连研究](external-ipv6-and-default-direct.md)列出了可复现的离线实验、当前限制和真机验证条件。

按应用直连的正式入口是 [VPN Splitter](evidence/ex-flow-11-single-product.md)，应用包内含后台服务和扩展。开发使用 `/bin/bash dev.sh external-flow-build --applications --sign`，并提供 `--identity`、`--team-id`、`--app-profile` 和 `--extension-profile`。运行 `/bin/bash dev.sh external-flow-build --help` 查看参数，签名资料仅留本机。使用 `python3 -B tools/external/product-dmg.py --app "$APP" --identity "$IDENTITY"` 构建签名 DMG。脚本不自动提交公证、安装、注册或授权。

要在同一个应用里连接 WireGuard，构建时再加 `--wireguard`。需要 Go，首次另加 `--fetch` 下载固定版本的引擎并核对哈希。签名描述文件须允许 packet-tunnel，缺少权限或引擎时构建失败，不产出安装包。见 [WG-INT-12](evidence/wg-int-12-wireguard-product.md)。

再加 `--openvpn` 编入 OpenVPN。首次可以直接用 `/bin/bash dev.sh external-flow-build --applications --wireguard --openvpn --fetch` 下载并核对两种引擎的依赖。另需运行本机协议测试时，用 `/bin/bash dev.sh openvpn-engine-build --fetch` 准备测试端。见 [OV-INT-01](evidence/ov-int-01-openvpn-product.md)。

`external-run` 打开和正式版相同的窗口，用来看界面和改清单。它没有系统权限，不能开启，数据存在自己的目录里（名称带 `Preview`），不会读取或搬走正式版的清单。

## 更新和运行

每次交付应用更新时，在 [product_version.py](../tools/external/product_version.py) 递增版本号。修复或小调整升补丁位，增加功能或大幅改版升次版本，不兼容变更升主版本。主程序和内嵌扩展共用版本号与 UTC 构建号，独立预览带 `-preview` 后缀。验证重编只更新构建号。覆盖安装前核对新旧版本与构建号，保留旧应用以便回退。

在原项目目录执行：

```bash
git pull --ff-only
/bin/bash dev.sh external-test
/bin/bash dev.sh external-run
```

`external-test` 是合成/离线回归，不运行本机网络采集。`external-run` 编译并打开开发预览，只用本机 ad-hoc 标识，不需要 Apple Development 证书、VPN 扩展授权或 Go。仍需现有 macOS 26+、Apple Silicon、Xcode/Swift 与 Python 开发环境；不会安装工具或下载依赖。只编译不打开时使用 `dev.sh external-build`。

预览构建目录为 `.local/external/build.*`，带扩展的应用构建目录为 `.local/external/flow.*`。失败时查看该次 `build.log` 的首个错误。不要通过删除锁、清空缓存或重置配置来处理构建失败。

## 看界面

不打开应用也能看每个画面。下面的命令用合成数据把窗口、菜单栏面板、导入、设置和卸载画成图片，浅色和深色各一张。加 `VPNSPLITTER_SCREENS_ONLY=03` 只画名称以 `03` 开头的。

```bash
VPNSPLITTER_SCREENS=/tmp/screens swift test --package-path Packages/ExternalCore --filter ScreenTests
```

README 的两张主窗口图取自 `ScreenTests` 的合成用例。设置 `VPNSPLITTER_SCREENS_ONLY=29-` 后运行上面的测试，检查 `29-home-light.png` 和 `29-home-dark.png`，确认只含合成数据，再更新 `docs/images/rules-light.png` 和 `docs/images/rules-dark.png`。

旧的侧边栏界面、Route Helper、诊断与监测页面已经移除，见 [ADR-EX-UI-05](adr/ADR-EX-UI-05-three-questions-one-page.md)。需要核对路由时，在首页使用“查网站走哪条路”。

[窗口 ADR](adr/ADR-EX-UI-05-three-questions-one-page.md) · [自动恢复 ADR](adr/ADR-EX-UI-02-one-list-one-switch.md) · [只读识别 ADR](adr/ADR-EX-INT-01-external-first.md) · [路线图](roadmap.md)
