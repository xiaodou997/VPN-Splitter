# VPN-Splitter

面向 macOS 的 VPN 分流客户端与第三方 VPN 兼容层，把“连接 VPN”与“哪些流量走 VPN”分离。

**日常只使用「应用程序」中的 VPN Splitter。** 单个签名 DMG 包含主程序、网络扩展和后台路由服务。更新沿用同一程序和本机规则。首次允许 macOS 的网络扩展与后台服务后，开启和关闭都在应用内完成。

1. **用哪个 VPN**，在最上面选一个：`VPN 应用`（你原来的 VPN 应用，在它里面保持连接）、`OpenVPN` 或 `WireGuard`（把 .ovpn / .conf 文件拖进来，由 VPN Splitter 连接；尚未真机验证，见 [OpenVPN](docs/evidence/ov-int-01-openvpn-product.md)、[WireGuard](docs/evidence/wg-int-12-wireguard-product.md)）。同一时间只用一个。
2. **设规则**。点「添加规则」，从应用、域名或 IP、国家和地区中选一种条件，再选直连或走 VPN。同一域名只需添加一次，对所有应用生效。域名、IP 和网段可混合粘贴，每行一项。见[单表规则示例](docs/evidence/rule-order-02-one-table.md)。
3. **点开启**。从上到下，第一条匹配的已启用规则生效，三种类型都可以排第一。新规则加在末尾。上下拖动后确认调整顺序，左右拖动圆点更改走法。行末菜单也能操作。末行显示未匹配的走法。使用「VPN 应用」时跟随原 VPN，关闭只停止分流。使用配置文件时，关闭会断开连接。
4. 开着时遇到睡眠、换网络或原 VPN 重连，会自动重新核对并继续，不用再点。也可以直接改清单；用配置文件连接时，更改有序规则、网站或 IP 后按提示重新连接。想在重启电脑后也自动继续，在「设置 → 通用 → 启动」打开“登录时自动打开并恢复”（默认关闭，尚未真机验证，见 [ADR-EX-UI-04](docs/adr/ADR-EX-UI-04-open-at-login.md)）。
5. 需要 VPN 才能打开的网站可能无法直接连接。遇到问题先拨到「关闭」，再看右上角的帮助。点首页下方的「查网站走哪条路」，输入网址、IPv4 或 IPv6 地址。两种地址走法不同时会提醒。查询只看系统选路，不打开网站，不保存记录。系统权限在「设置 → 权限」，组件、诊断和检查残留在「设置 → 高级」。 开着的 VPN 或分流自己停了时，会弹出系统通知，点它看原因；不需要时在「设置 → 通用 → 提醒」里关掉（尚未真机验证，见 [ADR-EX-UI-06](docs/adr/ADR-EX-UI-06-tell-when-it-stops.md)）。

**按国家或地区：** 最常见的用法是在「日常分流」中选择「国家和地区」，添加中国大陆直连，这样国内的服务器直接连接，其他的走 VPN。看的是服务器的 IP 归属地，不是网站属于哪家公司，可能有误差；走法不对时，把那个网站也加进清单。数据随应用打包，来自 [DB-IP](https://db-ip.com)，应用不联网更新。尚未真机验证，见 [ADR-RULE-GEO-01](docs/adr/ADR-RULE-GEO-01-regions.md)。

**IPv6：** 用 OpenVPN 或 WireGuard 时，同时有 IPv4 和 IPv6 的配置可以用，IPv6 也按清单走。只有 IPv6 的不支持：服务器地址只有 IPv6、VPN 只分配 IPv6 地址，或这台 Mac 所在的网络只有 IPv6。用 `VPN 应用` 时默认只分流 IPv4，可以[查询 IPv6 选路](docs/adr/ADR-EX-IP6-02-dual-stack-diagnosis.md)。看到可选的 IPv6 源地址也不能证明能直接上网。

**VPN 应用的 IPv6 分流试用**（[目的地](docs/adr/ADR-EX-IP6-03-session-routes.md)和[应用](docs/adr/ADR-EX-IP6-04-application-sources.md)，未真机验证）。先关闭分流，在「设置 → 高级」打开“试用 IPv6 分流”。回到「VPN 应用」选择方案。应用、地区和网站沿用原来的条目，IP 可以填公网 IPv6 地址或 /64～/128 网段。只选应用时，核对通过的直连组件才按应用分流。不要选择原 VPN 和它的组件。未指定应用的网站、IP 和地区对所有应用生效。常规方案应用行显示的 IPv6 匹配次数只说明代理看到了符合条件的连接，实际出口需另外验证。需要兼容的双栈网络和原 VPN，首次可能需要批准网络扩展和代理配置。试用开关只在本次运行有效，不随登录恢复。清单条目会保留，关闭试用或使用配置文件之前，请关掉手填的 IPv6 条目，退回旧版本前请移除它们。

试用只处理透明代理收到的新 TCP、UDP 连接，系统选路可能仍显示隧道。目标未被接管时，保留原路径。已经接管但直连失败的连接会结束。网站解析结果和其他站点共享 IP 时会一起受影响。关闭会话后撤销内存中的 IPv6 规则，结束对应转发，不写入或删除系统 IPv6 路由。

**编辑与检查**。在搜索框输入「让 Safari 直连」或「example.com 走 VPN」，核对预填的条件和走法后保存。按 ⌘T 打开「规则测试」，输入应用、域名、IP 或目的地区，点「开始测试」。点「试试优先」只对比新顺序，关窗不改清单，确认更改后才会保存。⌘K 另查系统选路，可把查询结果带入测试。批量操作和导入导出在「更多」里。详见[融合版交互与验证](docs/evidence/ex-ui-09-fork-window.md)。

**本次匹配**。有序代理可按行统计新连接首个目标的命中次数，交还原 VPN 的匹配也计入。没有分行数据时不显示。关闭显示可到「设置 → 通用」。计数不验证出口。

**方案与升级**。原来的两份清单分别保留为「日常分流」和「仅指定项目走 VPN」。在「管理方案」中可停止并切换，之后手动开启。共享同一方案时修改对各来源生效。改未匹配走法时复制一份，保留所有行的动作与顺序。删除自建方案前需解除各来源对它的关联。只有配置文件允许全网时，才可自由选未匹配时的走法。只允许部分地址的文件限用默认直连的常规规则。首次保存自建方案或高级条件后，旧版无法读取新版清单。回退前先导出规则，再移除高级条件、自建方案及旧版不识别的 IPv6 条目。

**有序分流试用**。例如第一行填 `*.github.com` 走 VPN，第二行选 Chrome 直连。Chrome 访问 GitHub 命中第一行，其余目标命中第二行。把 Chrome 移到最前，它访问 GitHub 也会直连。旧版限定应用的组合规则仍保留原范围。点「规则测试」查看预计匹配。测试不联网，不能说明真实出口。常规网站按解析地址处理，共享 IP 会一起受影响。混合走法或限定来源应用的目标规则改由代理匹配新 TCP、UDP 连接，网站依赖系统随连接提供的域名。条件不足又会改变决定时，默认 VPN 保留原路径，默认直连的配置文件可能拒绝这次连接。未接管的流量仍由系统决定。相关代码和限制见[设计决定](docs/adr/ADR-RULE-ORDER-01-unified-rules.md)，签名版真机尚未验证。

**卸载：** 先在「设置 → 高级 → 卸载」里点「卸载…」，再把「应用程序」里的 VPN Splitter 拖到废纸篓。只拖到废纸篓，可能会留下 VPN 配置、后台服务和登录项。清单和连接默认保留，重新安装后可以接着用；不需要时打开“同时删除清单、连接和密码”。macOS 会要求输入密码，有时要重启后才移除完。原来的 VPN 应用不受影响。这项功能尚未真机验证，见 [ADR-DIST-UNINST-01](docs/adr/ADR-DIST-UNINST-01-uninstall.md)。

[安装、权限和已知限制](docs/evidence/ex-flow-11-single-product.md) · [Chrome 公网对照结果](docs/evidence/ex-flow-10-direct-path.md) · [开发入口](docs/external-development.md)

## 开发资料

开发统一使用 `main`。以下构建入口用于维护和回归，日常使用无需启动这些工具。完整 WireGuard、OpenVPN 和跨厂商兼容性仍按各自技术门槛验证。

## 统一入口与后端失败处理：WG-INT-03

现在只需记住根目录 `dev.sh`：`/bin/bash dev.sh doctor engine` 一次列出环境缺项；`/bin/bash dev.sh run` 打开原 LocalDev，不需要 Python/Go；`/bin/bash dev.sh engine --fetch` 显式下载并构建候选，不运行产物。缺 Go 只阻断引擎，不阻断界面；不自动安装或修改全局工具配置。详见 [开发指南](docs/development.md)。

本轮提供候选 Adapter 的设置超时/失败门控和更新返回码检查，超时不再继续正常成功流程；不确定状态要求 Provider 重建，不把停止协议当作系统设置已撤销。源码/离线测试已提供，完整原生补丁应用和链接仍待 Mac 验证。界面仍为 LD-03B，签名继续暂停。[本轮证据](docs/evidence/wireguard-engine-03.md)、[构建指南](docs/wireguard-engine-build.md)。

## WireGuard 后端接入准备：WG-INT-01

新增 [ManagedSettings](Packages/ManagedSettings/README.md)：把 PolicyCore 约束计划转换为独立的 IPv4 设置草稿，并在 macOS 构造真实 NE 设置对象用于检查。系统路由不再从协议 AllowedIPs 推导；完整输入和上下文必须一致。没有连接 Provider、下载/链接协议核心或修改网络，LocalDev 界面仍为 LD-03B。

新检查入口是 `/bin/bash tools/managed/test.sh`；macOS 会额外执行原生对象测试，无需开发签名。固定的上游 revision 仅用于源码审查，不是发行依赖锁。范围、尚未完成的接入问题及验证见 [接入指南](docs/managed-wireguard.md)、[ADR-013](docs/adr/ADR-013-managed-settings-preparation.md) 和 [WG-INT-01 证据](docs/evidence/managed-settings-01.md)。

## LocalDev 模拟界面入口

先保存并完整退出旧 LocalDev，在仓库根目录执行（macOS 26+ / arm64、完整 Xcode 与 SDK 26+）：

```sh
git switch main &&
git pull --ff-only &&
/bin/bash tools/localdev/build.sh run
```

有未提交修改或分支分叉时保留工作并停止，不 reset、clean 或强制覆盖。无需先运行中间版本。窗口顶部应显示“本地开发模式：不接管网络”和 LD-03B。

独立普通 App 使用 ad-hoc 本地签名，不需要 Team ID / VPN profile，不嵌入或激活 Packet Tunnel。提供规则编辑与检查、WireGuard .conf 结构报告、用户确认后的本机 Keychain 保存/读取、重新导入与可重试清理。真实 VPN、Endpoint 名称解析、物理网络探测和 .ovpn 导入尚未实现。Keychain 读回不是认证结果，模拟成功不是 VPN 已连接。

展开“开发工具”可选择正常成功、认证失败、连接超时、成功后中断。每次先检查已保存策略，检查失败不启动模拟定时器；连接等待超过 3 秒结束尝试，取消/停止立即拒绝旧回调，失败只允许手动重试。最近 32 条固定事件仅留内存；“模拟网络变化”是手动注入，不探测系统。模拟不读取 Keychain，也不改变配置或网络。详见 [模拟流程与人工清单](docs/localdev-simulation.md)。

已导入的 WireGuard 策略可在展开区域点击“编辑参数”，调整接口/DNS 地址、监听端口、MTU、端点和保活间隔。AllowedIPs、Peer 身份/顺序和密钥不可在此修改。仅结构策略不访问 Keychain；有关联凭据时通过新随机引用读回验证后再清理旧项，不先删除旧凭据。详见 [参数编辑与恢复](docs/localdev-wireguard-editing.md)。

指南：[LocalDev 操作](docs/localdev.md)、[批量规则与布局验收](docs/localdev-rules.md)、[WireGuard 范围检查](docs/localdev-wireguard.md)、[Keychain 与恢复](docs/localdev-keychain.md)。先用仓库中的 `tests/fixtures/wireguard/synthetic-ipv4.conf` 和 `synthetic-reimport.conf` 验证，不上传真实配置或密钥。原 .conf 不会被修改或删除，必须继续保管。

源码更新不迁移草稿。旧 v1/v2 可以读取；确认结构导入至少使用 v2，首次凭据事务准备记录升级 v3，即使其后授权失败。旧程序会拒绝 v3，不手改版本、清空工作区或恢复旧 JSON 来回退。LD-03B 不新增工作区或凭据记录版本，不持久化模拟状态或过程记录。

统一离线回归，不触碰真实 Keychain 或网络：

```sh
/bin/bash tools/localdev/test.sh
```

已通过的 S1 `preflight` / `unsigned` 不要求重跑；原 unsigned 产物仍不可安装。首次真实 Managed 联调前再按 [S1-01 签名操作](docs/s1-01-build.md) 恢复开发签名；Developer ID、公证和 DMG 更晚处理。调序依据见 [ADR-007](docs/adr/ADR-007-localdev-before-signing.md)。

PolicyCore 完整独立测试仍按其自身入口执行：

```sh
swift test --package-path Packages/PolicyCore -Xswiftc -warnings-as-errors
swift test --package-path Packages/PolicyCore -c release -Xswiftc -warnings-as-errors
```

## 产品边界

首发 macOS 26.0+ / arm64；Swift/SwiftUI + 纯 Swift PolicyCore；目标发行方式是 Developer ID 签名公证后的 GitHub Release/DMG。新系统大版本单独验证。多配置、单活动会话；主场景默认 DIRECT、指定目标 VPN。

| 来源 | 连接者 | v0.1 目标（不是已全部实现） |
| --- | --- | --- |
| WireGuard .conf | VPN-Splitter | Managed Include/Bypass、IPv4 CIDR 与 DNS |
| OpenVPN .ovpn | VPN-Splitter | 证书或账号密码登录、服务器配置审核和本地分流；不支持一次性验证码 |
| 现有官方/定制客户端 | 原客户端 | 兼容的「默认 VPN」，清单内直连 |

用配置文件连接时，IPv6 跟随同一份清单（[ADR-MG-IP6-01](docs/adr/ADR-MG-IP6-01-ipv6-in-a-connection.md)，待真机验证）；用 VPN 应用时默认处理 IPv4，IPv6 仅限上述试用。连上后首页显示服务器、时长和流量（[ADR-MG-INFO-01](docs/adr/ADR-MG-INFO-01-connection-info.md)，待真机验证）。不提供多 VPN 叠加、完整 IPv6、REJECT 执行或系统级 Kill Switch。域名能力是受限 DNS-derived，不保证共享 IP 严格隔离。用 VPN 应用时暂不支持「默认直连」，默认不改第三方 DNS。不支持的策略拒绝启用。

## 设计、实现与证据

| 入口 | 内容 |
| --- | --- |
| [完整方案](docs/plan-v0.1.md) | 总目标与阶段门槛 |
| [需求](docs/requirements-v0.1.md) / [架构](docs/architecture.md) | 范围、组件与进程边界 |
| [规则与 DNS](docs/policy-dns-spec.md) | first-match、冲突、TTL、失败语义 |
| [安全与发行](docs/security-distribution.md) | 权限、凭据及发行原则 |
| [路线图](docs/roadmap.md) / [测试](docs/test-plan.md) | S0–S5、任务和验收 |
| [PolicyCore](Packages/PolicyCore/README.md) | 纯逻辑 API，不能直接安装为系统路由 |
| [S0 样本](docs/evidence/s0-single-target-user-result.md) | 用户实测与收尾缺口 |
| [T-P10](docs/evidence/s1-tp10-tests.md) / [S1-01](docs/evidence/s1-01-scaffold.md) | 真实执行与未测范围 |
| [LocalDev 整合](docs/evidence/localdev-main-integration.md) / [LD-02C](docs/evidence/localdev-02c-layout-and-batch.md) / [LD-03A](docs/evidence/localdev-03a-parameters.md) | 历史整合、布局/规则与参数编辑的回归和未验项 |
| [LD-03B](docs/evidence/localdev-03b-lifecycle.md) / [ADR-012](docs/adr/ADR-012-localdev-simulation-lifecycle.md) | 模拟生命周期、超时/取消边界及最新回归 |
| [ADR-008](docs/adr/ADR-008-localdev-edit-transactions.md) / [ADR-009](docs/adr/ADR-009-wireguard-structural-import.md) / [ADR-010](docs/adr/ADR-010-localdev-keychain-transactions.md) / [ADR-011](docs/adr/ADR-011-wireguard-parameter-editing.md) | 编辑事务、导入、凭据恢复及参数换绑 |
| [研究](docs/research.md) / [ADR-001](docs/adr/ADR-001-v0.1-baseline.md) / [ADR-002](docs/adr/ADR-002-signing-spike.md) / [ADR-006](docs/adr/ADR-006-policycore-infrastructure-and-peer-validation.md) | 架构决策及技术验证 |

总跟踪：Issue #1。S0 与 PolicyCore 原工作分支已合入，历史与证据保留。可选的远端已合并分支清理仍独立于日常更新：

```sh
# 先核查；不修改远端分支。
/bin/bash tools/cleanup-merged-branches.sh --check
# 明确删除两条已合入、且仍为审核时 SHA 的远端工作分支；不碰本地 worktree/分支。
/bin/bash tools/cleanup-merged-branches.sh --delete-merged
```

任何检查失败都停止，不 force reset、不 git clean。分支清理不影响阶段验收，也不是更新 LocalDev 的前提。

## 安全与许可证

真实配置、私钥、密码、令牌、签名资料、未脱敏日志不进仓库或公开 Issue。`.local/` 和 `Signing.local.xcconfig` 仅留本机，忽略规则不是隐私安全保证。自有代码为 [MIT](LICENSE)，编进应用的第三方组件和许可在应用的“设置 → 通用 → 开源许可”里列出（[ADR-DIST-LIC-01](docs/adr/ADR-DIST-LIC-01-licenses-in-the-app.md)），新依赖另审查。开发约定见 [AGENTS.md](AGENTS.md)。
