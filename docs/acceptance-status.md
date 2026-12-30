# 当前能力与验收状态

截至 2026-12-30，版本源为 [1.4.0](../tools/external/product_version.py)，[三段策略选择器](evidence/ex-ui-11-rule-policy.md)已做离线交互验证。最近一次公开签名构建为 [1.4.0（20261230.0942）](https://github.com/xiaodou997/VPN-Splitter/releases/tag/v1.4.0)。本页按版本和验证环境解释结果。原始目标见[需求规范](requirements-v0.1.md)，阶段退出条件见[路线图](roadmap.md)。

## 1.4.0 已确认的范围

| 层次 | 已有记录 | 仍待确认 |
| --- | --- | --- |
| 源码与界面 | [规则表和菜单栏](evidence/ex-ui-11-rule-policy.md)已接入三段策略与只读标签。离屏测试覆盖策略切换、编辑、保留原顺序和撤销 | 真实连接在切换策略后的匹配和出口 |
| 编译与发行 | [三来源构建、签名、公证与公开下载](evidence/dist-01-v1.4.0.md)已核对。主程序与包内扩展版本和构建号一致 | 干净环境的 Gatekeeper、首次安装和完整卸载 |
| 本机升级 | 从 1.3.0 覆盖安装并打开 1.4.0，清单摘要不变，分流关闭 | 当时系统仍启用 1.3.0 扩展。新版扩展和服务接替、实际双出口、停止及异常恢复均未验收 |

上一版的[签名和升级](evidence/ex-flow-22-app-language.md#130-签名版与本机升级)及[公开预览发布记录](evidence/dist-01-v1.3.0-prerelease.md)保留供核对。

## 按功能查证据

| 范围 | 已验证的样本 | 不能据此推断的能力 |
| --- | --- | --- |
| VPN 应用 · EX-01～08 | [20261226.0839 签名版](evidence/real-test-2026-12-26.md)在特定第三方 VPN 上验证过应用、网站和 IP 分流 | 1.4.0 同样通过、所有厂商兼容、未匹配时可默认直连 |
| 网页与规则 · RULE / DNS | [1.2.0 Chrome 可访问](evidence/ex-flow-21-web-dual.md)为 USER_REPORTED。现有[交互与计数](evidence/rule-order-03-interactions.md)、[通配符](evidence/rule-wild-01-wildcard-sites.md)、[地区](evidence/rule-geo-01-regions.md)有离线验证 | 网页真实出口、共享地址严格隔离、所有 DNS 路径与应用都能覆盖 |
| IPv6 | [双栈选路查询](evidence/ex-ip6-02-dual-stack-diagnosis.md)、[目的地](evidence/ex-ip6-03-session-routes.md)与[应用试用](evidence/ex-ip6-04-application-sources.md)有代码和离线证据 | 公网 IPv6 直连、双栈混合分流、停止后恢复 |
| WireGuard · WG-01～06 | [Linux 用户态引擎与握手](evidence/wg-int-12-wireguard-product.md)及上述 macOS 应用编译 | 在 Mac 上激活扩展、真实服务器握手、DNS、双出口和撤销 |
| OpenVPN · OV-01～08 | [本机回环协议测试](evidence/ov-int-01-openvpn-product.md)及上述 macOS 应用编译 | 真实服务器认证、系统网络设置、双出口、睡眠和切网 |
| 恢复与卸载 · REL / DIST | [20261227.1326 手动清理](evidence/ex-int-20-clean-up-what-was-left.md)移除了核对一致的 18 条自有路由 | 异常后的自动清理、[登录恢复](evidence/ex-ui-04-open-at-login.md)、[完整卸载](evidence/dist-uninst-01-diag-site-01.md) |

下一轮现场验证按 [VPN 应用](mac-test-sites.md)和[配置文件](mac-test-vpn-file.md)分别记录。系统选路、代理计数或单个网站能打开都不能单独证明真实出口。

## 较早的工程验证

[S0 单目标](evidence/s0-single-target-user-result.md)、[PolicyCore](evidence/s1-tp10-tests.md)、[前台执行器](evidence/ex-int-02-foreground-route-lease.md)、[WireGuard 原生构建反馈](evidence/wg-int-10-user-native-build.md)和 [LocalDev](evidence/localdev-03b-lifecycle.md)保留各自的适用范围。更多记录按任务编号查阅[证据目录](evidence/README.md)。
