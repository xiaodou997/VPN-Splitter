# RULE-ORDER-02 · 一张表决定匹配顺序

2026-12-28 · 从 main 的 `6764792` 开始 · RULE-02/06、UX-01/02、T-P01/02、T-U02 · [设计决定](../adr/ADR-RULE-ORDER-02-one-table.md)

## 使用方法

「添加规则」里选应用、域名或 IP、国家和地区中的一种，再选走法。应用和地区可多选。域名、IP 与网段可以混合粘贴，每行一项。域名和地区不再要求选应用。新的目标规则只需添加一次，所有应用都能匹配。

例如下面这张表，假设能确认应用、主机名和目标 IP。

| 顺序 | 条件 | 走法 |
| --- | --- | --- |
| 1 | 域名 `*.github.com` | 走 VPN |
| 2 | Chrome | 直连 |
| 3 | 中国大陆 | 直连 |
| 未命中 | 使用 VPN 应用 | 跟随原 VPN |

Chrome 访问 `api.github.com` 命中第 1 条。Chrome 访问其他网站命中第 2 条。把 Chrome 拖到最前，它再访问同一网站就会直连，其他应用仍会匹配 GitHub 规则。也可以把地区或 IP 放到最前。停用一行后直接跳过它。用「试算」对照移动前后，输入只在窗口内使用。

添加、批量粘贴或导入新规则时，已有规则优先级保持不变，新行追加到末尾。可以拖动或用行末菜单移到最前、上移、下移、移到最后。搜索时保留原序号，清空搜索后再移动。旧组合规则仍标明应用，修改目标不会变成全局规则。想让所有应用使用同一个网站规则，可以新增一条通用域名规则，核对位置后停用旧行。

## 代码和离线检查

- [编辑器](../../Packages/ExternalCore/Sources/ExternalPreview/RuleList.swift)只按当前选中的一种条件建行。在应用页选好程序后切到域名或地区，应用选择不会被带过去。新建、编辑与批量操作沿用原子保存逻辑、规则上限及权限。未改动磁盘格式、原始清单、已有连接的默认走法或代理协议。
- [产品测试](../../Packages/ExternalCore/Tests/ExternalPreviewTests/OrderedRulesTests.swift)在十个合成应用前放一条通用网站规则，逐个试算，再将其中一个应用移到网站上方。只有这个应用改变决定。覆盖、停用、重新开启、重读文件、批量输入顺序及旧组合范围均有断言。
- [代理测试](../../Packages/ExternalFlow/Tests/ExternalFlowCoreTests/RegionFlowTests.swift)使用合成应用身份、域名、目标地址和地区数据。四项条件同时成立时轮流放在最前，逐次核对交还原 VPN 与由代理直连的判定。未触发真实转发。

## 验证记录

macOS 27.2.1 arm64，Xcode 27.2。Swift 包的 Debug 和 Release 均使用警告即错误。

| 检查 | 结果 |
| --- | --- |
| external-test | 两种配置各执行 ExternalPreview 165 项、ExternalCore 122 项，零失败。渲染各跳过 1 项，另行运行。Python 19 项通过 |
| external-flow-test | 两种配置各通过 ExternalFlowWire 13 项、ExternalFlow 109 项，Python 26 项通过 |
| tests/dev 与 ScreenTests | 开发入口 17 项通过。设置 VPNSPLITTER_SCREENS_ONLY=26，生成 14 张合成界面图。核对浅色和深色下的规则表、目标编辑、旧规则范围 |
| external-flow-build --applications --wireguard --openvpn | 完整未签名编译链接通过。WireGuardKit 闭包捕获、传统头文件映射、跳过 App Intents 元数据的警告仍在。未安装、未激活 |

第一轮两个配置文件测试仍假定新网站总在第一行，导致按错位的序号核对解析状态，且超限场景误关掉已有 IP。现按新增后的顺序核对网站，确认第 33 个网站被拒绝，关闭该网站后可再次通过。上限未改。两项定向和完整回归均通过。

## 现场检查 · NOT RUN

在授权、隔离且有恢复办法的环境使用新签名版。在两个应用中向能确认主机名、地址及出口的受控目标分别发起新连接，调整同一张表的顺序后重复。分别核对 TCP、UDP、IPv4 和显式试用的 IPv6。配置文件连接提示重连时先重连。关闭后核对原 VPN 和临时项。域名缺失且影响不同走法时仍按 [ORDER-01](../adr/ADR-RULE-ORDER-01-unified-rules.md) 保守处理，试算不能作为公网出口证据。
