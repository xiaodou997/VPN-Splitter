# VPN-Splitter 开发约定

先读 docs/plan-v0.1.md、docs/roadmap.md、docs/adr/ADR-001-v0.1-baseline.md。文档目标、代码合并、编译成功与真机通过必须分别报告。

## 当前工作流

每次交付新版应用时按改动幅度递增 `tools/external/product_version.py` 中的版本号。修复和小调整升补丁位，新增功能或大幅界面更新升次版本，不兼容变更升主版本。同一版的验证重编沿用版本号。覆盖安装前核对新版本与构建号均高于已安装版，主程序与内嵌扩展两项一致。

用户已明确授权直接修改并推送 main，且表示最近 UI、WireGuard、Keychain 三批更新包均未下载。交付统一为 main；不要要求用户下载或依次套历史包，也不要把包已生成当成用户已安装。每次从最新远端起点整合、执行可用回归、核对完整源码后再非强制更新 main；本地只需 git pull --ff-only 和原构建入口。最新证据见 docs/evidence/localdev-main-integration.md。

用户已授权把 S0 与 PolicyCore 合入 main，并以 main 进行本地真机开发。只删除已确认合入且没有新增提交的远端工作分支；不改写历史、不删除用户本地分支、worktree 或 .local 数据。合并不关闭未满足的技术门槛。S0 实测证据见 docs/evidence/s0-single-target-user-result.md；S1 纯逻辑证据见 docs/evidence/s1-tp10-tests.md。

## 当前优先级：External MVP 优先（2026-09-29）

用户最新确认：先把第三方 VPN 做到基本可用；WireGuard 保留现有成果，待 External MVP 后补最小真机闭环；OpenVPN 于 2026-12-25 按用户要求恢复并完成代码（ADR-OV-INT-01），真机测试等功能做完后统一进行。OpenVPN 的账号、密码和私钥由应用自己的私有文件保存，不放钥匙串，这是用户的决定；WireGuard 的密钥仍在钥匙串。External 当前除 Route Bypass 外新增 Flow Bypass 研究线，用于应用/域名规则；未通过真机前不能把 APPLICATION/DOMAIN-* 冒充可执行。见 docs/adr/ADR-EX-INT-01-external-first.md、docs/external-development.md 与 docs/roadmap.md。该 ADR 替代 ADR-001 D09 的排队顺序，不修改各阶段验收门槛或 EX-01～08/OV-01～08 范围。

WG-INT-10 正式集成 unsigned 已有 USER_REPORTED PASS，见 docs/evidence/wg-int-10-user-native-build.md；不是可用 VPN/签名/双出口验收。已有产物、48eee07 和 S0 单目标路径证据保留，不要求重做。无需先执行 provider-build --sign 才能推进 External。

界面 4.0（docs/adr/ADR-RULE-ORDER-01-unified-rules.md）由用户确认替代 UI-07 的三段开关和无序清单。主窗口、菜单栏只显示关闭和开启。上方仍是 VPN 应用 / OpenVPN / WireGuard，同时只用一个，文案统一叫“VPN 应用”。原来的 except、only 各自保留为一个基础方案，各来源可以选择或复制方案，保存到 lists.json。按 ADR-RULE-ORDER-02 用一张表。新建只选一种条件（应用、域名或 IP、国家和地区），目标规则跨应用共享。严格按全表顺序首次命中，无类别优先级。新规则追加到末尾，编辑不自动移位。历史组合规则保留原应用范围，不自动扩大。旧的同向规则继续按既有执行逻辑处理。不同走法或应用加目标使用独立协商的有序代理试用，不能给同一会话另外写全局网站和 IP 路由。网站需要系统提供的主机名。外部未匹配仍跟随原 VPN，不能用有序规则开放通用外部默认直连。状态与文案集中在 SplitProduct、SplitSummary、RuleRowStatus，不能把试算当作实际出口。下方旧界面记录按对应版本理解，未替代实际验收门槛。

EX-INT-01 在 Packages/ExternalCore 提供实际 macOS 只读采集、IPv4 路由形态识别和 PolicyCore DIRECT 预览。dev.sh external-run 打开和正式版相同的窗口，仅 ad-hoc 签名，没有系统权限，不能开启，数据存在自己的 Preview 目录里，不碰正式版的清单；external-build 只编译；external-test 是离线回归，无需 Go 或开发签名。原 run/test、WG/S1 源码和权限保持不变。不要把新预览说成已集成到 LocalDev 或已能应用分流。

旧的认证 Route Helper、恢复面板、统一隧道候选和 Flow 桥界面已随界面 3.0 移除（external-helper-build、external-helper-test、provider-build --unified 不再存在），下文提到它们的部分是历史记录。历史交付推进至 EX-INT-03D、EX-INT-10（真机已通过）与 EX-FLOW-02/03（数据面已实现、真机仅 LAN 样本）：03D 把旧恢复 marker 的只读审计/安全清除搬进认证 Helper/GUI；EX-INT-10 按 ADR-EX-INT-10 实现 Route Helper 域名解析（DOMAIN/DOMAIN-SUFFIX 仅 apex 经系统 resolver 展开为 /32 直连提案、解析失败整体拒绝、sustained 每 60 秒后台重解析 diff 增删自有路由），真机证据见 docs/evidence/ex-int-10-route-domain-realmachine.md（DOMAIN ifconfig.me 双出口 + 跨 60 秒重解析 + 停止 DELETE + noRecovery；单域名单 A 记录样本，多 IP/漂移/SUFFIX 真机未覆盖）；DOMAIN-KEYWORD/APPLICATION 当时整体拒绝。正式版由后台路由服务在一个会话内执行网站、IP 和应用分流，域名由 App 解析、服务只收地址，见 docs/adr/ADR-EX-RULE-03-sites-in-the-service-session.md（代码完成，未编译、未真机验证）。用 .conf/.ovpn 连接时清单也能填网站，由扩展解析并每分钟更新 /32 路由，见 docs/adr/ADR-MG-RULE-01-sites-in-a-connection.md（离线测试与 unsigned 编译通过，未真机验证）。用配置文件连接时 IPv6 跟随同一份清单：该走 VPN 的 IPv6 始终进隧道，VPN 带不了的由扩展当场回绝、不外泄也不静默丢弃，见 docs/adr/ADR-MG-IP6-01-ipv6-in-a-connection.md（离线测试与 unsigned 编译通过，未真机验证）；用 VPN 应用时默认只处理 IPv4。EX-IP6-03/04 在「设置 → 高级」增加本次运行有效的 IPv6 试用，限默认 VPN 的应用、地区、网站和公网 IPv6 地址或 /64～/128。应用直连按已核实的签名标识和本次组件的代码目录哈希授权。双栈配置用 DualV2，匹配计数不能当作出口证据，见 docs/adr/ADR-EX-IP6-04-application-sources.md。选中的 IPv6 通过同一个透明代理，在租期内转发 TCP/UDP，不改系统 IPv6 路由，停止丢弃会话表，见 docs/adr/ADR-EX-IP6-03-session-routes.md（未真机验证）。手填 IP-CIDR6 遇到未开启试用或配置文件连接时必须拒绝，不能静默漏掉。用配置文件连上后首页显示服务器、时长和流量，扩展的报告只含序号和数字、不含地址，见 docs/adr/ADR-MG-INFO-01-connection-info.md（同样未真机验证）。首页能分别查 IPv4 和 IPv6 的系统选路，遇到不同路径要提醒；检查物理网卡可用的源地址也不代表公网验证通过，不能据此放行。只查系统 DNS 和系统选路，不打开网站、不保存，见 docs/adr/ADR-EX-IP6-02-dual-stack-diagnosis.md；「设置 → 高级」里的卸载按固定顺序移除本应用在系统里的部分，见 docs/adr/ADR-DIST-UNINST-01-uninstall.md。两项都未真机验证。应用在系统或用户目录里新增任何保存的东西时，同时加进卸载。设置里的“登录时自动打开并恢复”默认关闭，状态以 macOS 的登录项为准，只恢复注销、重启或关机时开着的那一种；注销时不询问、不取消退出，见 docs/adr/ADR-EX-UI-04-open-at-login.md（未真机验证）。开着的 VPN 或分流自己停了时发一条系统通知，只用 SplitStop 里固定的文字，不放原因、网站名和地址；用户自己的操作和会自动恢复的情况不通知，见 docs/adr/ADR-EX-UI-06-tell-when-it-stops.md（未真机验证）。应用分流的代理配置在关闭后停用但保留，只有卸载时删除，这样 macOS 只问用户一次，见 docs/adr/ADR-EX-FLOW-18-one-proxy-configuration.md。签名版真机测试的进度和缺陷见 docs/evidence/real-test-2026-12-26.md。增加或升级编进应用的第三方组件时，同时核对 tools/external/licenses.py 的清单，见 docs/adr/ADR-DIST-LIC-01-licenses-in-the-app.md。FLOW-01 验证 Transparent Proxy 的来源应用/hostname 元数据，FLOW-02/03 按 ADR-EX-FLOW-02/03 实现 TCP+UDP 的 DIRECT relay（fail-closed、有界、纯计数报告，DNS 目的端口 53 在拦截层排除），真机仅 LAN 目标通过、互联网 DIRECT 受第三方 VPN kill switch 限制按设计不可用，APPLICATION/DOMAIN-* 在 Flow 层不宣称可执行。canApply=false 的观察/预览不是 Helper 权限，不得直接拿它写路由。保持原 VPN 的认证、进程、默认路由与 DNS；不做 External Include、按应用分流、厂商泛化承诺或无限抢路由。未知/冲突拒绝，没有完整执行路径就明确说明。

## LocalDev 历史调序与持续安全边界

以下保留 ADR-007 时期的背景；当前开发优先级以上方执行链为准，已有数据和权限边界不变。

用户已确认暂停开发签名，先做无网络副作用的配置/规则/诊断界面。先读 docs/adr/ADR-007-localdev-before-signing.md 和 docs/localdev.md；它们调整开发调度，不关闭 S0–S5 真实技术门槛。已有 S1 preflight / unsigned 与旧版 LocalDev 开窗为 USER_REPORTED 成功，不要求重做，也不能作为 LD-02B 新版 GUI/Keychain 验收。入口为 /bin/bash tools/localdev/build.sh run；现有 unsigned 产物仍不可安装。

LocalDev 独立工程在 apps/macos/LocalDev/，仅 ad-hoc 签名、无 NE entitlement/扩展；AppCore 复用 PolicyCore。当前 LD-02B 包含单编辑事务、WireGuard 结构导入及配置范围检查、显式本机 Keychain 适配和可重试清理；原生 SDK / Keychain / GUI 验证仍须证据。不把模拟或规划能力预设报告为真实连接/探测，不向普通 JSON、报告或日志添加密钥和原始配置。正式扩展共享和首次真实隧道前签名另验。

统一离线入口 /bin/bash tools/localdev/test.sh：AppCore Debug/Release warnings-as-errors 与 tests/localdev 合同测试；不会打开程序、使用真实 Keychain 或修改网络。故障注入替身不能计作系统 Keychain 通过。先用 tests/fixtures/wireguard 合成夹具做 Mac 验证，再考虑真实配置。凭据准备阶段可能升级 workspace v3；不通过清空 JSON、手改版本、放宽 ACL 或删除锁文件解决失败。详见 ADR-008/009/010 与 docs/localdev-keychain.md。

## 已确定边界

macOS 26.0+、arm64、Swift/SwiftUI、纯 Swift PolicyCore、Developer ID/DMG、自有代码 MIT。主场景 Include；External 首发仅经验证的 Bypass。一次一个会话，不自动叠加隧道。

不提供系统级 Kill Switch、完整 IPv6、REJECT 执行、URL 级或任意进程正则兼容。网站规则由系统解析成地址后按地址选路：`example.com` 只代表它自己；`*.example.com`（保存为 `DOMAIN-SUFFIX`）包括它和所有子域名，只接管这些域名的 DNS 查询，先更新路由再回答，见 docs/adr/ADR-RULE-WILD-01-wildcard-sites.md（代码完成、离线测试通过，未真机验证）。关键字、`www.*.com` 和 `*.com` 不支持，输入时拒绝并说明，不能当成 example.com。后台服务只登记本应用在 127.0.0.1 上的端口，不解析 DNS 报文。网站和 IP 的数量上限在应用、服务、恢复记录和 C 代码四处，改动时一起改。用 VPN 应用时，应用规则由透明代理执行，只支持「默认 VPN」。用配置文件连接时，应用、网站和 IP 可以一起选：隧道按地址分流，选中的应用由同一扩展里的透明代理送出或送进隧道，「默认直连」只选应用时仍由系统按应用分配；代理没有运行时写明没有生效，VPN 照常，见 docs/adr/ADR-MG-APP-01-applications-in-a-connection.md（代码完成、离线测试通过，未真机验证；「默认直连」混选若真机不通过就撤回）。国家和地区（保存为 `GEOIP` 和两个字母）由同一个透明代理查目的地址，对所有应用生效，不写成路由；数据是 `third-party/dbip/regions.bin`，只用 `tools/external/regions.py` 生成，随扩展打包，应用不联网更新，要保留“IP Geolocation by DB-IP”的署名，见 docs/adr/ADR-RULE-GEO-01-regions.md（代码完成、离线测试通过，未真机验证）。不支持的策略在应用前拒绝，不能静默略过。DNS resolver 选择不等于数据路由。

## 实现与验证

按 S0–S5 门槛推进，允许无网络副作用的纯逻辑并行。每个提交引用任务/需求/测试编号，列出权限影响、失败/恢复路径、已执行与未执行测试。新架构、依赖或保证变更先更新 ADR。

已存在 tools/s0/ 只读工具、tests/s0/ 合成测试与 Packages/PolicyCore/ 纯逻辑库。使用 python3 -m unittest discover -s tests/s0 -v；核心使用 swift test --package-path Packages/PolicyCore -Xswiftc -warnings-as-errors，并以 -c release 重跑。Python 仅用于开发工具/测试，不是产品运行依赖。

S1-01 原生 Xcode 工程在 apps/macos/；操作见 docs/s1-01-build.md。tools/s1/build.sh 只构建，不安装/激活；tests/s1/ 只做离线合同检查。Provider 有意返回1001，须真实日志证明已进入；没有协议后端时禁止配置默认隧道吸收流量。签名账号、profile 与 Signing.local.xcconfig 留在本机。不要把 parse/plist 测试称为 xcodebuild 或真实签名通过。

## 代码与系统边界

PolicyCore 不依赖 UI、NetworkExtension、root 或系统网络 API。用户规则必须保持 first-match 等价；WireGuard 协议 AllowedIPs 与系统路由分离。IPv4ConstrainedPolicyCompiler 仅检查调用方提供的拓扑和 peer 集合，不能把 planning-only 输出直接安装；能力 presets 不是真实探测结果。

Managed 通过 Network Extension，不启动第二个独立隧道。Helper 只接受身份/参数/epoch 验证后的结构化有限操作，不接受通用命令。route 退出码 0 不证明写入成功或归属。只撤销可安全认领的修改，歧义不删，不恢复整个旧路由表。正式版的后台服务可以按恢复记录逐条和内核核对，完全一致才撤，条件见 docs/adr/ADR-EX-INT-20-clean-up-what-was-left.md（手动清理真机通过，会话意外结束后的自动清理未真机验证）；提示用户重启之前，先确认没有不用重启的办法。

## 安全与证据

不提交真实配置、密钥、密码、令牌、签名私钥、provisioning profiles 或未脱敏网络资料。使用合成夹具。S0 原始输出只保存在 .local/s0/，并非已脱敏，不能上传整个目录。执行改变路由/DNS/系统扩展的操作前需现场授权、隔离环境和恢复办法；不在共享 CI 盲目运行。不禁用 SIP、Gatekeeper 或企业强制策略来使测试通过。

复制第三方内容前检查许可；根 LICENSE 不重新许可依赖。证据位于 docs/evidence/，缺环境写 BLOCKED/NOT RUN，用户反馈标 USER_REPORTED。不把模拟、源码存在或上游可用当成实际 VPN 已验证。
