# MG-INFO-01、DIST-LIC-01 · 连接信息和开源许可

2026-12-26 · WG-05、UX-04、DIST-02、T-U03、T-U06 · 决策见 [ADR-MG-INFO-01](../adr/ADR-MG-INFO-01-connection-info.md) 和 [ADR-DIST-LIC-01](../adr/ADR-DIST-LIC-01-licenses-in-the-app.md)

环境：macOS 27.2、arm64、Xcode 27.2、Swift 6.4.2。没有签名、安装、激活扩展或改动系统网络。

| 项目 | 状态 |
| --- | --- |
| 源码：流量计数、服务器序号、首页两行、许可生成和页面 | 已完成 |
| App 与扩展用苹果 SDK 编译链接，unsigned | PASS（`external-flow-build --applications --wireguard --openvpn`） |
| 编译出的应用包里有 8 个组件的许可，应用的读取方式能找到 | PASS |
| 真实的 OpenVPN 核心对本机 127.0.0.1 上的测试服务端：收发字节数与发出的包一致 | PASS |
| 真实的 WireGuard 数据通道计数，加密引擎是替身 | PASS |
| 首页和许可页离线渲染，浅色和深色 | 已查看 |
| 仓库离线测试 | PASS，见下表 |
| 签名、安装、真机连接、真实服务器 | NOT RUN |

离线测试证明计数和显示正确。关闭或遮住窗口后停止询问，这一点用替身测过开关，系统的通知要在真机上确认。

## 覆盖的情况

| 内容 | 位置 |
| --- | --- |
| 报告的格式，太短或内容不对时拒绝 | `ManagedTrafficRulesTests` |
| 只计进出引擎的包；当场拒绝的 IPv6 和丢弃的包不计 | `packet-flow-test`、`test_session.py` |
| OpenVPN 重新连接、换服务器后流量接着累计，服务器跟着更新；认不出的服务器不显示 | `openvpn-test` 会话场景 |
| 服务器回应前不显示；重连时时长不归零；没人看时不询问；断开后清空 | `ManagedConnectionTests` |
| 多台服务器、只有 IPv6 的服务器节点、时长和流量的文字 | `ManagedConnectionTests` |
| 许可只列编进去的组件；缺少或不一致时构建失败；MPL 的提交号和地址与锁定文件相同 | `tests/external_flow` |

## 许可清单怎么核对的

- Go 部分：看 `libwg-go.a` 的符号，只有 `golang.org/x` 的 crypto、net、sys。gVisor、btree、`x/time` 没有链接。
- OpenVPN 部分：用编译器列出桥接文件实际包含的 690 个头文件，逐个看许可标记。除 MPL-2.0 和 BSL-1.0 外，只有一个 Unicode 转换文件。带 GPL、APSL 和 BSD 标记的文件没有参与编译。
- `go.LICENSE.reference` 与 Go 1.27.1 和三个模块自带的 LICENSE 逐字节相同，`unicode.LICENSE.reference` 取自已校验的 OpenVPN 3 Core 源码包。没有新下载。

## 离线测试

包测试在 Debug 和 Release 下各跑一次，警告按错误处理。

| 入口 | 结果 |
| --- | --- |
| ExternalCore，合同 `tests/external` | 213 + 29 项通过，另有 1 项跳过 |
| ProviderConfiguration，准入合同 `tests/provider` | 171 + 23 项通过 |
| `provider-runtime-test` | 14 项通过，其中 WireGuard 会话 25 个场景 |
| `packet-flow-test` | 14 项通过，其中数据通道 20 个场景 |
| `openvpn-test` | 20/20，其中会话 37 个场景 |
| PolicyCore、AppCore、WireGuardSupport | 85 + 212 + 29 项通过 |
| ManagedSettings，合同 `tests/managed` | 53 + 7 + 7 项通过 |
| ProviderSession | 19 + 31 项通过 |
| ExternalFlow、ExternalFlowWire、ExternalExecution、ExternalControl | 84 + 9 + 107 + 43 项通过 |
| `tests/external_flow` | 22 项通过 |
| `tests/wireguard`、`external_helper`、`external_execution`、`localdev`、`s0`、`s1`、`dev` | 通过；`wireguard` 跳过 2 项，`s0`、`s1` 各跳过 1 项 |

`packet-flow-lock.json` 里一个自有文件的哈希随本次改动更新，第三方源码的哈希没有变。

## 只能在真机确认

操作步骤见 [Mac 测试单 · 连接 VPN 配置文件](../mac-test-vpn-file.md)第 16、17 项。
