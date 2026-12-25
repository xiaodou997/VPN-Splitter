# OV-INT-01 · 正式版直接连接 OpenVPN

2026-12-25 · S3-01～05 · 决策见 [ADR-OV-INT-01](../adr/ADR-OV-INT-01-openvpn-in-the-product.md)

环境：macOS 27.2、arm64、Xcode 27.2、Swift 6.4.2。没有签名、安装、激活扩展或改动系统网络。

| 项目 | 状态 |
| --- | --- |
| 源码：导入、账号密码、连接、断开、重连、三种走法 | 已完成 |
| 引擎编译（固定版本，校验哈希） | PASS |
| 真实 OpenVPN 协议，只用本机 127.0.0.1 | PASS |
| App 与扩展用苹果 SDK 编译链接，unsigned | PASS（`external-flow-build --applications --wireguard --openvpn`） |
| 仓库离线测试 | PASS，见下表 |
| 界面离线渲染，浅色和深色 | 已逐张查看 |
| 签名、安装、真机连接、真实服务器 | NOT RUN |

本机的服务端使用 openvpn3 自带的服务端协议代码和临时生成的证书，不是 OpenVPN 2.x，也不是服务商的服务器。隧道网卡、系统设置和网络观察器是替身。它证明协议、加密和数据包往返成立，不证明 macOS 上的路由、DNS 和出口正确。

## 覆盖的情况

| 编号 | 内容 | 位置 |
| --- | --- | --- |
| T-O01 | UDP 和 TCP；账号密码、证书、两者都用、带密码的私钥 | `tests/openvpn/test_engine.py` |
| T-O02 | tls-auth 加 key-direction、tls-crypt；密钥不对时建立不了会话 | 同上 |
| T-O03 | 服务器下发路由、全部走 VPN 和 DNS：只计数，不执行 | `test_engine.py`、`test_session.py` |
| T-O04 | 三种走法、直连例外、DNS 取舍（设置对象，不是实际出口） | `test_session.py`、`Packages/ManagedSettings` |
| T-O05 | 密码错误、服务器身份不符、服务器证书过期、客户端证书不被接受：拒绝，不重试，不放松核对 | `test_engine.py` |
| T-O06 | 一次性验证码、网页登录、未知设置：明确停止 | `test_engine.py`、`OpenVPNImportTests` |
| T-O07 | 脚本、插件、路径、替身文件：不执行，不读取 | `OpenVPNImportTests`、`ManagedOpenVPNTests` |
| T-O08 | 每个阶段停止、重连、换网络、过期回调；没有第二个 utun | `test_engine.py`、`test_session.py` |
| SEC-01 | 账号密码只在自己的文件夹，权限 0600；不出现在清单、系统配置和描述文字里；移除时一起删除 | `ManagedOpenVPNTests`、`ManagedConnectionTests` |
| 界面 | 导入、缺文件、只能部分地址时的走法、密码错误后重新输入并连接 | `ManagedConnectionTests`、`ScreenTests` |

运行方式：

```bash
/bin/bash dev.sh openvpn-engine-build --fetch
/bin/bash dev.sh openvpn-test
```

不签名也能查看界面，图片里只有合成数据：

```bash
VPNSPLITTER_SCREENS=/tmp/screens swift test --package-path Packages/ExternalCore --filter ScreenTests
```

## 离线测试

包测试在 Debug 和 Release 下各跑一次，警告按错误处理。

| 入口 | 结果 |
| --- | --- |
| `openvpn-test` | 19/19，其中 17 项使用真实引擎和真实服务端 |
| `test`（AppCore 与 LocalDev） | 212 + 66 项通过 |
| `provider-test`（ProviderConfiguration 与准入） | 152 + 23 项通过 |
| `external-test`（ExternalCore 与合同） | 207 + 29 项通过 |
| `tools/managed/test.sh`（ManagedSettings 与合同） | 49 + 4 + 7 项通过 |
| `external-flow-test`、`external-helper-test`、`external-execution-test`、`provider-runtime-test`、`packet-flow-test`、`engine-test` | 通过 |

`external-helper-test` 第一次与其他套件同时运行时，读取包清单超过 30 秒而失败，单独重跑通过。`packet-flow-test` 原先只在 Linux 上跑过，在 Mac 上因替身框架缺少类型而无法编译，本次改了替身的编译顺序。

## 只能在真机确认

操作步骤见 [Mac 测试单 · 连接 VPN 配置文件](../mac-test-vpn-file.md)。

- 真实服务商的配置能否导入和连接，出口和 DNS 是否符合所选走法。
- 换 Wi-Fi、睡眠唤醒后能否自己接上，重连期间该走 VPN 的流量不外泄。
- 退出或强制结束应用后，路由和 DNS 是否恢复。
- 原有的扩展授权升级后是否继续有效。

## 已知情况

移除 WireGuard 连接后，上一次交给扩展的那份记录仍留在钥匙串里，直到下次保存连接时才被替换。这是以前就有的，本次没有改。OpenVPN 没有这个问题。
