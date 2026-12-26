# RULE-WILD-01 `*.example.com` 通配符

2026-12-26 · 决策见 [ADR-RULE-WILD-01](../adr/ADR-RULE-WILD-01-wildcard-sites.md) · RULE-01～04、DNS-01～05、UX-02、T-D01/02/04/10/12

## 完成了什么

- 清单里可以写 `*.example.com`，包括 `example.com` 自己和它下面所有层级的子域名。三种 VPN 都支持。`*google*`、`www.*.com` 和 `*.com` 输入时拒绝并说明。
- 只接管清单里这些域名的查询。先更新路由，再把地址告诉程序。
- 用 VPN 应用时由应用在 127.0.0.1 上回答，后台服务只登记系统的临时 DNS 项。用 OpenVPN 或 WireGuard 时由扩展在隧道里回答。
- 清单里这一行会显示“打开它的网站时生效”，用到以后显示“正在直接连接，3 个域名”或“正在走 VPN，3 个域名”。
- 后台服务一次会话的网站和 IP 上限从 64 增加到 192，恢复记录和底层写路由的 C 代码使用同一个数。

## 离线验证（本机，macOS 27.2，arm64）

| 检查 | 结果 |
| --- | --- |
| PolicyCore、ProviderConfiguration、ManagedSettings、ExternalControl、ExternalExecution，Debug，警告按错误处理 | 通过 |
| ExternalCore，Debug 和 Release | 各 237 项通过，界面图用例单独运行通过 |
| `tests/provider_runtime`、`tests/openvpn`、`tests/packet_flow`、`tests/provider`、`tests/managed` | 通过 |
| `tests/external`、`tests/external_flow`、`tests/external_execution` | 通过 |
| `./dev.sh external-flow-build --applications --wireguard --openvpn`（unsigned） | 编译通过，没有警告 |

专门为通配符增加的测试：

- **先有路由再回答：** 应用、WireGuard 会话和 OpenVPN 会话各一组。回答到达程序时，路由已经在设置里。
- **照原样回答：** 虚拟地址、内网地址、后台服务拒绝的地址都不让网站打不开，也不结束会话。
- **关闭顺序：** 先撤 DNS，再撤路由。应用分流继续时，只撤通配符的部分。
- **回答的端口停止工作：** 结束这次分流，系统恢复原来的 DNS。
- **同时查 40 个子域名：** 合并成较少的几次路由更新，全部得到地址。
- **本机回环上的真实端口：** 50 个并发查询，其中有慢的，都得到自己的回答。
- **断线重连、换网络、换了 VPN 的 DNS：** 已经安排的地址继续有效。
- **请求校验：** 后台服务拒绝顶级域名、空域名、`*`、大写、重复、超过 16 个和 1024 以下的端口。

测试中发现并改正：底层 C 代码的会话总数上限仍是 256，和新的 192 + 192 不一致，满载时会失败。现在是 384，合同测试核对每一层的数。

## 真机：NOT RUN

以下只能在真机上确认，测试项已加进[网站与 IP 测试单](../mac-test-sites.md)的第 11c～11e 项和 [VPN 配置文件测试单](../mac-test-vpn-file.md)的第 12a、12b 项：

- 系统的临时 DNS 项是否生效，关闭后 `scutil --dns` 是否恢复原样。
- 浏览器第一次打开新的子域名时，会不会因为更新系统设置而多等或重试。
- 浏览器打开自己的加密 DNS 时，通配符不生效，这是已知限制。

