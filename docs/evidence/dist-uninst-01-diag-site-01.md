# DIST-UNINST-01、DIAG-SITE-01 · 完整卸载和查网站走哪条路

2026-12-26 · SEC-03、DIST-02、S5-04、DIAG-01、DIAG-03、UX-05、T-U03、T-U07、T-E11 · 决策见 [ADR-DIST-UNINST-01](../adr/ADR-DIST-UNINST-01-uninstall.md) 和 [ADR-DIAG-SITE-01](../adr/ADR-DIAG-SITE-01-which-way-a-site-goes.md)

环境：macOS 27.2、arm64、Xcode 27.2、Swift 6.4.2。没有签名、安装、激活扩展或改动系统网络，也没有在这台 Mac 上执行过卸载。

| 项目 | 状态 |
| --- | --- |
| 源码：卸载的五步、确认页和结果页，网站查询和结果页 | 已完成 |
| App 与扩展用苹果 SDK 编译链接，unsigned | PASS，没有警告（`external-flow-build --applications --wireguard --openvpn`） |
| 选路查询在真实 macOS 上与 `route -n get` 对照，3 个地址，只读、不发数据 | PASS，接口相同 |
| 新界面离线渲染，浅色和深色 | 已生成，抽查正常 |
| 仓库离线测试 | PASS，见下表 |
| 停用真实的系统扩展、注销真实的后台服务、移除真实的 VPN 配置和钥匙串条目 | NOT RUN |
| 签名、安装、真机连接、真实服务器 | NOT RUN |

卸载的测试用替身代替系统部分，文件只在临时目录里删除。它证明顺序、停下的条件和说明正确，不证明 macOS 会怎样回应。

## 卸载覆盖的情况

| 内容 | 位置 |
| --- | --- |
| 开着时先关闭并核对，再移除其他部分；默认保留数据 | `SplitRemovalTests` |
| 连接 VPN 时等系统报告已断开，之前什么都不移除 | `SplitRemovalTests` |
| 临时路由没有确认撤销时，后面的都不动，恢复后可以重试 | `SplitRemovalTests` |
| 用户取消系统窗口后停下，应用还能继续用 | `SplitRemovalTests` |
| 其中一项失败时继续移除其他系统部分，数据不删；重试后完成；需要重启时写明 | `SplitRemovalTests` |
| 只删自己的普通文件夹；符号链接、别的名称和普通文件都拒绝 | `SplitRemovalTests` |
| 完成后不能再开启，可以退出 | `SplitRemovalTests` |
| 账号、密钥和配置记录全部删除，不碰别的文件 | `ManagedCredentialVaultTests`、`ManagedConfigurationFilesTests`、`ManagedOpenVPNTests` |
| 先移除系统配置，再删它对应的记录 | `ManagedSelectionDeliveryTests` |
| 没有注册过后台服务时不向系统提出移除 | `RouteServiceTests` |
| 停用扩展用系统的停用请求；只有卸载页的按钮能开始；没有命令行或提权 | `tests/external_flow` |

## 查网站覆盖的情况

| 内容 | 位置 |
| --- | --- |
| 从完整网址里取域名，拒绝网段、IPv6 和看不懂的内容 | `SiteAnswerTests` |
| 在清单里且生效、没有生效、地址是虚拟的、开关关着、只有上下级域名 | `SiteAnswerTests` |
| 不在清单里却直接连接的三种原因：共用 IP、本地网络、原来的 VPN 没有接管 | `SiteAnswerTests` |
| 没有开启时说明开启后会怎样，四种走法 | `SiteAnswerTests` |
| 地址走法不同、没有网络、系统没有说明时不给出肯定的结果 | `SiteAnswerTests` |
| 域名只查一次，IP 不查 DNS；查不到、太慢和关闭窗口 | `SiteQueryTests` |

## 离线测试

包测试在 Debug 和 Release 下各跑一次，警告按错误处理。

| 入口 | 结果 |
| --- | --- |
| ExternalCore，合同 `tests/external` | 230 + 29 项通过，另有 1 项跳过（渲染界面的测试，单独运行通过） |
| ProviderConfiguration，准入合同 `tests/provider` | 175 + 23 项通过 |
| `provider-runtime-test` | 14 项通过，其中 WireGuard 会话 25 个场景；ProviderSession 19 + 31 项通过 |
| `packet-flow-test` | 14 项通过，其中数据通道 20 个场景 |
| `openvpn-test` | 20/20，其中会话 37 个场景 |
| PolicyCore、AppCore、WireGuardSupport | 85 + 212 + 29 项通过 |
| ManagedSettings，合同 `tests/managed` | 53 + 7 + 7 项通过 |
| ExternalFlow、ExternalFlowWire、ExternalExecution、ExternalControl | 84 + 9 + 107 + 44 项通过 |
| `tests/external_flow` | 23 项通过 |
| `tests/wireguard`、`external_helper`、`external_execution`、`localdev`、`s0`、`s1`、`dev` | 通过；`wireguard` 跳过 2 项，`s0`、`s1` 各跳过 1 项 |

## 只能在真机确认

- 卸载：[Mac 测试单 · 连接 VPN 配置文件](../mac-test-vpn-file.md)第 20～24 项。
- 查网站：同一张单第 18 项，以及 [Mac 测试单 · 网站与 IP 分流](../mac-test-sites.md)第 11 项。
