# 从源码开发 VPN Splitter

在仓库根目录运行 [dev.sh](../dev.sh)。用 `/bin/bash dev.sh help` 查看全部入口。现有工作副本从 `main` 用 `git pull --ff-only` 更新。遇到分叉或冲突时先保留本地改动，不要清空目录或强制重置。

## 预览界面

开发环境为 macOS 26+、Apple Silicon、完整 Xcode、macOS SDK 26+、Swift 6+ 和 Python 3.9+。Python 用于构建和测试，应用运行时不依赖 Python。预览不需要 Go、开发者证书或 VPN 配置。

```sh
/bin/bash dev.sh doctor
/bin/bash dev.sh external-test
/bin/bash dev.sh external-run
```

`doctor` 会单列可选的引擎环境。界面环境通过时，即使缺少指定版本的 Go 也能运行预览。`external-run` 使用产品界面和独立的 Preview 数据目录，只有本机临时签名，没有可供开启分流的系统权限。只想编译时用 `/bin/bash dev.sh external-build`。离屏截图和更多选项见 [External 开发入口](external-development.md)。

## 构建带扩展的应用

| 构建内容 | 命令 |
| --- | --- |
| VPN 应用、网络扩展和后台路由服务 | `/bin/bash dev.sh external-flow-build --applications` |
| 再编入 WireGuard | `/bin/bash dev.sh external-flow-build --applications --wireguard --fetch` |
| 三个来源全部编入 | `/bin/bash dev.sh external-flow-build --applications --wireguard --openvpn --fetch` |

带 WireGuard 的构建需先用 `/bin/bash dev.sh doctor engine` 核对工具链。[构建锁](../third-party/wireguard-go/build-lock.json)接受 Go 1.26.8 或 1.27.1。其他补丁版本也可能被拒绝。可仅为当前终端选择已安装的匹配版本。脚本不代为安装工具。

`--fetch` 允许下载固定的公开依赖。首次构建需要准备对应缓存，之后可省略这个参数。OpenVPN 还可用 `/bin/bash dev.sh openvpn-engine-build --fetch` 单独准备引擎和本机测试端。版本、来源、许可证和补丁见[第三方声明](../THIRD_PARTY_NOTICES.md)。

以上应用构建默认 **unsigned**，仅验证编译和链接，不安装、不启动、不激活扩展。签名构建需自己的 Developer ID、团队标识和匹配主程序及扩展能力的描述文件。签名参数和 DMG 入口见 [External 开发入口](external-development.md)。签名、公证、安装、扩展接替和实际出口分别核对，见 [1.3.0 构建记录](evidence/ex-flow-22-app-language.md#130-签名版与本机升级)。

## 选择回归范围

下表命令均从仓库根目录运行。前四组覆盖 Swift 的 Debug 和 Release 以及相应合同测试，不用实际 VPN。

| 改动 | 命令 |
| --- | --- |
| 规则、方案、主窗口、只读诊断 | `/bin/bash dev.sh external-test` |
| 透明代理、有序规则、扩展消息、开源许可 | `/bin/bash dev.sh external-flow-test` |
| 后台路由服务、事务、撤销与恢复记录 | `/bin/bash dev.sh external-execution-test` |
| 连接配置与旧版 LocalDev | `/bin/bash dev.sh provider-test` 和 `/bin/bash dev.sh test` |
| WireGuard 桥接和生命周期 | `/bin/bash dev.sh engine-test`、`/bin/bash dev.sh packet-flow-test`、`/bin/bash dev.sh provider-runtime-test` |
| OpenVPN | `/bin/bash dev.sh openvpn-test`。已构建测试端时包含 127.0.0.1 回环协议测试，缺少测试端时请留意 NOT RUN |
| S0、S1、开发入口 | 分别对 `tests/s0`、`tests/s1` 和 `tests/dev` 运行 `python3 -m unittest discover -s 目录 -v` |

修改纯规则核心时，单独运行 [PolicyCore](../Packages/PolicyCore/README.md) 的两种配置。

```sh
swift test --package-path Packages/PolicyCore -Xswiftc -warnings-as-errors
swift test --package-path Packages/PolicyCore -c release -Xswiftc -warnings-as-errors
```

真实路由、DNS 和扩展验证需事先获得现场授权，准备隔离环境和恢复办法。分别参考 [VPN 应用测试单](mac-test-sites.md)和[配置文件测试单](mac-test-vpn-file.md)。结果写入[脱敏证据](evidence/README.md)。

## 目录和旧入口

- 预览输出位于 `.local/external/build.*`，应用构建位于 `.local/external/flow.*`。失败先查看对应的 `build.log`。不要删除锁文件、清单或凭据来排障。
- `.local/wireguard-engine` 和 `.local/openvpn-engine` 下的固定源码、模块和下载缓存供离线重建使用。SwiftPM 的包内 `.build` 为编译缓存。部分 `.local` 子目录还保存私有记录、签名资料和回退副本，不能整目录清空或上传。
- `/bin/bash dev.sh run` 打开[独立 LocalDev 模拟界面](localdev.md)。`engine`、`engine-flow` 和 `provider-build` 分别用于[引擎](wireguard-engine-build.md)、[包通道](wireguard-bridge.md)与早期 [Provider 验证](evidence/wg-int-10-provider-runtime.md)。日常预览使用 `external-run`。
