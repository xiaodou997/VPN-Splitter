# v0.1 开发路线图与任务拆分

## 当前交付与下一步

2027-01-02 · [EX-GUARD-03](evidence/ex-guard-03-candidate.md) 1.11.0 断线保护试验已完成签名候选构建，未安装、未启用。仅显式 --guard 构建包含过滤器，正式版仍为 1.10.0。待隔离现场实测。

2027-01-02 · [EX-GUARD-02](evidence/ex-guard-02-offline.md) 独立的新连接过滤原型及试验清单。签名应用和 IPv4 仅做离线规则判断，正式版未启用过滤器，旧连接和真实出口待验。

2027-01-02 · [EX-GUARD-01](adr/ADR-EX-GUARD-01-lock-intent.md) 断线可预锁，直连和关闭保留选择，仅代理生效。当前为离线逻辑，未接系统过滤器，未提供断线保护。

2027-01-01 · [1.10.0 本机交付](evidence/dist-01-v1.10.0-local.md)。应用和 DMG 已签名、公证并附票。1.10.0（20270101.1518）已覆盖安装并打开。2027-01-02 用户反馈验证通过（USER_REPORTED PASS），系统已启用同版本扩展。网站出口和视频性能仍缺少分项实测记录。未公开发布。

2027-01-01 · [EX-DIAG-03 网站诊断与设置](evidence/ex-diag-03-site-report.md)。1.10.0 的网站诊断按服务域名汇总新连接，建议由用户核对保存。直连 DNS 按方案保存，IPv6 记住开关，均默认关闭。双栈会话自动恢复和网络验证边界不变。下一步为签名版现场对照。

2027-01-01 · [EX-PERF-17 双栈 UDP 下载与视频连接诊断](evidence/ex-perf-17.md)。1.9.0 实时连接可筛选 UDP/443、IPv6 和转发异常。UDP 回包按对端复用系统地址。已用内存替身对照，尚未验证真实 QUIC 吞吐和播放体验。下一步推进网站诊断与规则建议。

2027-01-01 · [EX-DNS-03 指定直连网站 DNS 试用](evidence/ex-dns-03-selected-websites.md)。1.8.0，默认关闭。只对一次外部有序会话中明确选择、规则可确认直连的普通 A 查询试用物理网络 DNS。保留全局 DNS 和原 VPN。真实查询路径、CDN 调度和播放性能待现场验证。下一阶段对照 QUIC、双栈和转发开销。

2027-01-01 · [RULE-SITE-01 网站分类](evidence/rule-site-01-website-groups.md)。1.7.0 内置 16 个服务分类和 1 个国内精选合集，沿用全表首次匹配。仅按可核对的域名判断，不改 DNS。下一步评估 DNS 和 CDN 调度，真实出口和播放表现待验证。

2027-01-01 · [EX-DIAG-02 实时连接](evidence/ex-diag-02-live-connections.md)。1.6.0 首先支持「VPN 应用」有序分流下按需观察新连接、筛选和从域名预填规则。跟随原 VPN 的连接没有下载统计。签名版真机验证待做。后续按[分阶段设计](adr/ADR-EX-DIAG-02-live-connections.md)推进网站分类、DNS 和 CDN 调度、协议与性能对照、网站诊断。

2027-01-01 · [1.5.1 本机测试包](evidence/dist-01-v1.5.1-local.md)。应用和 DMG 已签名、公证并附票，1.5.1（20270101.1256）已覆盖安装并打开，打开时分流关闭。随后只读复查已启用 1.5.1 扩展，实际出口待测。未公开发布。

2027-01-01 · [PERF-16 三来源累计性能与容量核对](evidence/perf-16.md)。对照优化前的 c7cc133。125 个新地址使用临时文件日志时，末批授权 P95 在无网页候选、已有 256 条候选时分别降低 19.1%、62.4%。WireGuard 单包回环速率约翻倍，OpenVPN TCP 大批量仍有尾延迟回退。队列和中继上限未变。只交付测试与报告，三来源未签名构建通过。下一步在授权隔离环境验证实际出口、同线路容量和长稳。

2027-01-01 · [EX-PERF-15 空闲唤醒和资源](evidence/ex-perf-15.md)。路由服务只为已接受的连接检查租约，UDP 延后不可能到期的检查。无客户端服务替身 5 分钟中断唤醒 574 → 6 次，混合空闲中继 CPU 时间下降约 9.9%，混合唤醒中位数增加 2.1%。长期 TCP 成本未改善，保留原逻辑。三来源未签名编译通过，未安装或做真机能耗验收。下一步核对全链路容量和资源边界。

2027-01-01 · [EX-PERF-14 透明代理中继名额回收](evidence/ex-perf-14.md)。TCP 和 UDP 在同一任务退出前归还名额。并发名额测试 P95 下降 55.6%，内存管道短中继 P50 下降 6.0%。混合回环两种测法方向不同，系统建连收益未确认。拨号计时器原型撤回。三来源未签名编译通过，未安装或验证真实出口。下一步核对空闲唤醒和资源占用。

2027-01-01 · [MG-PERF-13 系统包通道回写](evidence/mg-perf-13.md)。整批写入原型未通过首包撤权和尾批交付，保留逐包写入。OpenVPN 复用会话内协议数组，合成回写每包耗时下降 6.2%～8.0%，协议回环部分尾延迟仍有回退。WireGuard 候选在 IPv4 小包测试中回退，已撤回。三来源未签名编译通过，真实系统回写和长期资源待验。下一步评估透明代理与中继。

2027-01-01 · [EX-PERF-12 重复网页查询和地址授权](evidence/ex-perf-12.md)。有序网页会话复用刚确认且仍有效的相同绑定，稳定续租可按协商只带表版本和接口号。离线实际地址队列测试中，重复查询和后续授权合计 P95 从 242.21 ms 降至 1.11 ms。首次查询未见稳定改善，单独授权 P95 增加。三来源未签名构建通过。仅更新源码，真实首字节、长期资源和出口待验。

2027-01-01 · [MG-PERF-11 WireGuard 同批系统线程核对](evidence/mg-perf-11.md)。新回环入口将 Go 状态与 Instruments 线程状态对齐。一次 14.30 ms 回包里，发送协程有一段 4.34 ms 处于 Syscall，原生线程其中 4.25 ms 被抢占。历史秒级等待仍未复现。仅交付测试和记录，三来源未签名编译通过，macOS 26.x 真机和实际线路待验。下一步优先评估 VPN 应用的网页确认、地址授权与首字节等待。

2027-01-01 · [EX-INT-21 异常关闭后自动恢复](evidence/ex-int-21-retry.md)。1.5.0 在「VPN 应用」分流异常停止时自动检查并清理一次，确认成功后重开。程序崩溃后在同一次系统启动中重新打开，也会尝试恢复之前运行的分流。主动关闭不恢复。三来源未签名编译通过，真机待验。

2027-01-01 · [MG-PERF-10 WireGuard 同批调度分析](evidence/mg-perf-10.md)。新增有界回环捕获，分别核对同一批及其最慢阶段的六个协程。一批 27.81 ms 的回包中，输入协程已就绪却等待 23.93 ms。272 个自然测试进程没有重现上轮接近 10 秒的等待，根因未定。只更新测试和记录。三来源未签名编译通过，真实线路和稳定性待验。

2027-01-01 · [MG-PERF-09 WireGuard 慢回包定位](evidence/mg-perf-09.md)。回环夹具新增套接字和 Go 调度观测。两次接近 10 秒的等待分别发生在回程内核打标之后和客户端 TUN 读出末包之前。同批调度证据尚缺，根因未定。仅交付测试工具和记录，产品执行路径不变。三来源未签名编译通过，真实线路和稳定性待验。

2027-01-01 · [MG-PERF-08 WireGuard 工作协程与接收端点](evidence/mg-perf-08.md)。单对端已限并行度的会话按方向启动 2 个数据工作协程，握手不变。相同 UDP 来源复用已有端点。单发大包、CPU 与分配改善，IPv6 大批量收益不稳定。无分段长跑再次出现近 10 秒回包，分段测试在旧版定位到一次 1.69 秒的 UDP 回程等待，两者是否同因仍待复查。只更新 main 源码，三来源未签名构建通过，真实线路和稳定性未验收。

2026-12-31 · [MG-PERF-07 WireGuard 输入队列](evidence/mg-perf-07.md)。等待中的 Go 读者直接接收首包，原本限制为 6 的单对端会话将 Go 并行度调整为 5。UDP 回环下大批量输入 P95、累计分配和 CPU 下降。单包连续收发、8 包长跑尾延迟和定速上下文切换存在回退，一次近 10 秒的回包尚未解释，发布前需复查。只交付 main 源码，未签名编译通过，真实隧道与长期资源待验。

2026-12-31 · [MG-PERF-06 WireGuard 的 UDP 收发与调度](evidence/mg-perf-06.md)。macOS 单报文减少分配，单对端在默认设置下限制 Go 并行度。本机 UDP 回环的大包连续处理速率提高约 10%，CPU 和峰值内存下降。部分输入尾延迟增加，高负载下有吞吐回退。三来源未签名构建通过，只交付 main 源码。真实系统包通道、出口、不同机型与长期资源待验。

2026-12-31 · [MG-PERF-05 WireGuard 输入交接](evidence/mg-perf-05.md)。短批次优先尝试就绪提交，拥塞时回到原工作队列。锁定的两个协议核心通过内存互通，三来源未签名构建通过。单包连续收发改善，大批量收益不稳定。只更新 main 源码，真实出口、系统包通道和长期内存待验。

2026-12-31 · [MG-PERF-04 OpenVPN 输入线程与本机回环](evidence/mg-perf-04.md)。核心取完一批后直接请求下一批，仍只允许一批在途。真实核心与本机服务端回环、内存和线程检查、三来源未签名构建通过。只更新 main 源码。大批量吞吐未见明显变化，真实系统回调、出口和长时间资源待验。

2026-12-31 · [MG-PERF-03 配置文件连接的收发优化](evidence/mg-perf-03.md)。WireGuard 在一份 MTU 内取就绪包，OpenVPN 单包直接交给同步接口，通配域名的本地应答先检查目的地址。保留授权、停止和双向各 32 格上限。仅更新 main 源码。真实系统包通道、出口、持续吞吐和资源仍待验。

2026-12-31 · [EX-PERF-02 突发地址授权与 UDP 转发](evidence/ex-perf-02.md)。按变更量规划应用地址，直接定位回执，保留逐条核验和每批 8 个的上限。UDP 普通 IP 端点按二进制处理。离线回归和三来源未签名编译通过，真实 UDP 出口、吞吐和长时间资源待验。仅更新 main 源码，公开包不变。

2026-12-31 · [EX-PERF-01 第一批性能优化](evidence/ex-perf-01.md)。固定网段只解析一次，规则覆盖按需计算，连接按已知地址释放，等待新网页候选的 DNS 查询可提前收到核实的回执。离线回归和三来源未签名编译通过。只交付源码，1.4.0 公开包未变。真实活动会话的资源、网页延迟、双出口和恢复待验。

2026-12-30 · [1.4.0 已发布](https://github.com/xiaodou997/VPN-Splitter/releases/tag/v1.4.0)。[EX-UI-11](evidence/ex-ui-11-rule-policy.md) 在「策略」列提供直连、代理、关闭，保留首条匹配和原顺序。主程序与内嵌扩展均为 1.4.0（20261230.0942）。[签名、公证、本机升级与公开附件](evidence/dist-01-v1.4.0.md)均已核对。原有规则保留，分流关闭。系统仍启用 1.3.0 扩展，实际接替和真实出口待验。

2026-12-30 · [v1.3.0 首个公开预览版](https://github.com/xiaodou997/VPN-Splitter/releases/tag/v1.3.0)已发布。标签指向构建提交 `c6ead4c`，安装包与本机公证版本一致。已[核对公开下载和校验文件](evidence/dist-01-v1.3.0-prerelease.md)。本次发布不改变 S0–S5 验收状态。

2026-12-30 · [1.3.0 签名、公证与本机升级](evidence/ex-flow-22-app-language.md#130-签名版与本机升级)。主程序和内嵌扩展均为 1.3.0（20261230.0630）。包含独立语言选择、本地应用规则与自动网页识别。已覆盖安装并打开，规则未变，分流关闭。系统仍启用 1.2.0 扩展，新扩展接替与真实出口待验。

下一项是核对新版组件接替，并分别按 [VPN 应用](mac-test-sites.md)和[配置文件](mac-test-vpn-file.md)测试实际出口、停止和异常恢复。各项已有证据见[验收状态](acceptance-status.md)。日常操作见[使用指南](user-guide.md)，源码入口见[开发指南](development.md)。

## 历次交付记录

下列条目按当时版本保留。“当前”“下一步”、旧构建命令和验收结论均以该条记录的时间为准。原 S0–S5 任务与退出条件从[执行规则](#1-执行规则)开始。

2026-12-30 · [EX-FLOW-22 / EX-UI-10 应用选择与独立语言设置](evidence/ex-flow-22-app-language.md)。核实主程序后，可确认本地构建或资源异常的应用。完全无签名的应用仅能停用保存。「设置 → 通用」可直接切换中英文，默认简体中文。预览版已验证切换、记忆和应用选择。签名版真实分流和恢复待验。

2026-12-30 · [EX-FLOW-21 自动识别网页与 IPv6 试用共存](evidence/ex-flow-21-web-dual.md)。用户反馈安装版 1.2.0 手动开启后 Chrome 可以访问。新源码默认在符合条件的混合方案中识别网页，记住高级设置的关闭选择，可以同时试用 IPv6。[设计决定](adr/ADR-EX-FLOW-21-web-dual.md)保留逐目标路径核对。离线测试和三来源未签名构建通过。未升版或安装，真实双栈出口及恢复待验。

2026-12-30 · [1.2.0 签名、公证与本机升级](evidence/ex-flow-20-ordered-web.md#120-签名版升级)。主程序和内嵌扩展为 1.2.0（20261230.0437）。已正常停止旧版分流并覆盖安装，规则保持不变，新版已启动且分流关闭。试用默认关闭，扩展接替和网页实际访问由用户现场测试。

2026-12-30 · [EX-FLOW-20 混合方案网页域名识别试用](evidence/ex-flow-20-ordered-web.md)。仅「VPN 应用」IPv4 有序方案可手动试用，默认关闭。DNS 提供候选，扩展先核对 HTTP 或 TLS 中的名称再决定是否直连。按 [ADR-EX-FLOW-20](adr/ADR-EX-FLOW-20-ordered-web.md) 保留原路径和现有权限。离线回归和三来源未签名编译通过。签名版 Chrome、共享地址双出口与恢复仍待现场验证，待明确要求出包后统一升版。

2026-12-30 · [EX-UI-09F 规则行菜单与域名试算提示](evidence/ex-ui-09f-rule-menu-and-hostname.md)。行末菜单可点击整块区域。混合方案中，若去掉域名就不能确定走法，试算提示实际连接可能沿用 VPN 路径或被拒绝。1.1.1 现场观察到 Chrome 新连接缺少主机名，未改变分流策略。只更新源码，待明确要求出包后统一升版。

2026-12-30 · [EX-UI-09E 图标与主窗口共用猫头鹰](evidence/ex-ui-09-fork-window.md#ex-ui-09e)。已更新源码和两套图标资源。当前安装版仍是 1.1.1。等用户反馈并明确要求出包后，再统一升版和打包。

2026-12-30 · [EX-UI-09D 应用图标](evidence/ex-ui-09-fork-window.md#ex-ui-09d)。1.1.1 使用带蓝橙分支的猫头鹰图标。正式版签名、公证、覆盖安装及运行中图标核对通过。开发版带独立标记。菜单栏状态符号和分流逻辑未变。

2026-12-30 · [EX-UI-09 融合版主窗口与规则测试](evidence/ex-ui-09-fork-window.md)。1.1.0 将双线岔路放入规则行内，保留猫头鹰和一句话预填。规则测试移入独立弹窗，改顺序先预览再确认。离线回归、预览构建、三来源签名编译、公证和本机覆盖安装通过，已打开新版验证规则测试。分流保持关闭，扩展更新、服务接替、真实出口和恢复仍待验证。

2026-12-29 · [EX-UI-08 紧凑主窗口、Mac 菜单和中英文](evidence/ex-ui-08-compact-window.md)。首页可复制版本和构建号。规则工具栏收拢常用操作，文件、VPN、规则和帮助菜单提供原生入口。预览版操作和签名包检查通过，未替换正在使用的应用。

2026-12-29 · [EX-FLOW-19 应用身份、多版本与命令行工具](evidence/ex-flow-19-application-identity.md)。添加时核验应用，首页按原序号列出异常。用户可原位修复、明确确认后停用异常行，或让同一开发者的多个有效版本共用规则。真实出口与恢复待现场验证。

2026-12-29 · [EX-INT-18-FIX-01 修复后台服务回复被拒时的闪退](evidence/ex-int-18-fix-01-xpc-reply.md)。用匿名 XPC 连接复现旧版崩溃，修正 App 的错误回调，保留签名校验。签名版覆盖升级和服务接替仍待现场验证。

2026-12-28 · [RULE-ORDER-03 原生交互与分行计数](evidence/rule-order-03-interactions.md)。补齐试算提优、批量操作与撤销、方案管理、导入及菜单栏入口。按 [ADR-RULE-ORDER-03](adr/ADR-RULE-ORDER-03-interactions.md) 只统计能确定首行的新连接，未接管的流量没有计数。签名版真实出口、重连、撤销和异常恢复仍待验证。

2026-12-28 · [RULE-ORDER-02 单表优先级](evidence/rule-order-02-one-table.md)。新建规则只选应用、域名或 IP、国家和地区其中一类，类型之间可以交错排序。全表首条匹配生效，已有组合规则保留原范围。实际网络验证待做。

2026-12-28 · [UI 4.0 与统一规则](evidence/rule-order-01-unified-rules.md)。按 [ADR-RULE-ORDER-01](adr/ADR-RULE-ORDER-01-unified-rules.md) 改成关闭、开启，增加有序规则、应用范围、方案与离线试算。外部、OpenVPN、WireGuard 有序代理已接入，现场验收仍为 NOT RUN。此前 EX-INCLUDE 的厂商研究保留，通用第三方默认直连不开放。

2026-12-28 · P2.1 [EX-INCLUDE-02 三款客户端与启动顺序](evidence/ex-include-02-startup-order.md)。两种顺序的合成测试得到相同的应用计划和地址例外。ExpressVPN 的 Mac 界面提供按应用选择，优先验证其原生能力。StrongVPN 和 NordVPN 的 Mac 客户端尚无同等证据。只更新研究和离线测试，未联动原客户端，未改默认出口。下一项先验证同目标两应用，不能据此宣称已支持第三方默认直连。

2026-12-28 · P1 [EX-IP6-04 按应用和组件分流 IPv6](evidence/ex-ip6-04-application-sources.md)。只选应用也能在本次运行试用，应用和扩展需同时更新。四类选择都有代码，默认关闭。下一步为[真机测试单 12a～12j](mac-test-sites.md)的实际出口、混合规则与恢复。P0 仍由用户自行测试。

2026-12-28 · P2 [第三方 VPN 的默认直连规划](external-ipv6-and-default-direct.md)。先按具体客户端版本核对官方能力，随后对比同一目标的两个应用，再验证混合规则和退出恢复。通过单个样本不代表其余连接默认直连。仅规划，未改模式开关或默认路径。

2026-12-28 · P1 [EX-IP6-03 地区、网站、IPv6 地址与关闭恢复](evidence/ex-ip6-03-session-routes.md)。在 VPN 应用的「默认 VPN」模式下，通过「设置 → 高级」明确开启 IPv6 试用。这一版只处理目的地，按应用选择见后续 EX-IP6-04。按[设计决定](adr/ADR-EX-IP6-03-session-routes.md)，临时表只在扩展和应用内存中，停止或到期后撤销，不写系统 IPv6 路由。未安装，真机验收待做。

2026-12-28 · P1 第一步 [EX-IP6-02 双栈选路诊断](evidence/ex-ip6-02-dual-stack-diagnosis.md)。查网站时分开显示 IPv4、IPv6，有条件时只读比较物理网卡的 IPv6 源地址选择。离线测试和未签名编译通过，未打包安装，未验证第三方 VPN 的公网 IPv6 出口。用 VPN 应用时仍只分流 IPv4。下一步在授权的隔离环境验证单应用 IPv6 直连，P0 仍由用户自己测。

2026-12-27 · S4-04 [EX-UI-07 默认 VPN / 默认直连](adr/ADR-EX-UI-07-default-path.md)。三段开关现在是“关闭 / 默认 VPN / 默认直连”。“默认 VPN”选中的直连，“默认直连”选中的走 VPN。原清单和上次选择不变。已通过[离线回归和完整未签名编译](evidence/ex-ui-07-external-research.md)，没有打包安装，P0 由用户自行验证。下方历史记录保留当时的名称。

2026-12-27 · [EX-IP6-01 / EX-INCLUDE-01 第三方 VPN 研究](external-ipv6-and-default-direct.md)。五项离线实验通过。IPv6 建议先分开诊断两种地址族的路径，再验证按应用直连。第三方“默认直连”不能简单反转现有清单，需先核实客户端支持、身份和出口。两项均未开放，保持原 VPN 的认证、路由和 DNS。

2026-12-26 · S4-04/S5-04 [EX-UI-05 界面 3.0](evidence/ex-ui-05-three-questions-one-page.md)，决策见 [ADR-EX-UI-05](adr/ADR-EX-UI-05-three-questions-one-page.md)。窗口从上到下只有三件事：用哪个 VPN、怎么走、选中什么。三种 VPN 是并排的标签，关闭、全局 VPN、局部 VPN 是一个三段开关，应用、网站和 IP 是三类。清单合并成两份，三种 VPN 共用，旧清单第一次打开时自动搬过来。旧的开发版界面、Route Helper 和统一隧道候选已删除。离线测试和 unsigned 编译通过，没有打包安装，真机未执行。

2026-12-26 · RULE/DNS [RULE-WILD-01 `*.example.com` 通配符](evidence/rule-wild-01-wildcard-sites.md)，决策见 [ADR-RULE-WILD-01](adr/ADR-RULE-WILD-01-wildcard-sites.md)。清单里可以写 `*.example.com`，包括它自己和所有子域名，三种 VPN 都支持。只接管这些域名的 DNS 查询，先更新路由再回答，关闭后系统恢复原来的查询方式。离线测试和 unsigned 编译通过，没有打包安装，真机未执行，测试项已加进[网站与 IP 测试单](mac-test-sites.md)和 [VPN 配置文件测试单](mac-test-vpn-file.md)。

2026-12-26 · RULE/EX-02 [MG-APP-01 用配置文件连接时，应用和网站、IP 一起选](evidence/mg-app-01-applications-in-a-connection.md)，决策见 [ADR-MG-APP-01](adr/ADR-MG-APP-01-applications-in-a-connection.md)。用 OpenVPN 或 WireGuard 时，全局可以单独排除某个应用，局部可以同时选应用、网站和 IP。改应用不用重新连接。不需要后台服务，不写路由。离线测试和 unsigned 编译通过，真机未执行，测试项已加进 [VPN 配置文件测试单](mac-test-vpn-file.md)；局部混选若真机不通过就撤回。

2026-12-27 · RULE/EX-02 [RULE-GEO-01 按国家或地区分流](evidence/rule-geo-01-regions.md)，决策见 [ADR-RULE-GEO-01](adr/ADR-RULE-GEO-01-regions.md)。清单里多了“地区”一类，例如全局 VPN 里选中国大陆，国内的服务器直接连接，其他的走 VPN。对所有应用生效，三种 VPN 都能用，改地区不用重新连接。由扩展里的透明代理查目的地址，不写成路由；数据来自 DB-IP，随应用打包。离线测试和 unsigned 编译通过，真机未执行，测试项已加进[网站与 IP 测试单](mac-test-sites.md)和 [VPN 配置文件测试单](mac-test-vpn-file.md)。

2026-12-27 · S4-04/S5-04 [EX-UI-06 意外停止时发系统通知](evidence/ex-ui-06-tell-when-it-stops.md)，决策见 [ADR-EX-UI-06](adr/ADR-EX-UI-06-tell-when-it-stops.md)。开着的 VPN 或分流自己停了时弹出系统通知，说明现在怎么走，不含网站名、地址和原因，点开看窗口。用户自己关闭、切换和自动恢复时不通知。默认打开，可以在设置里关掉。离线测试和 unsigned 编译通过，没有打包安装，真机未执行，测试项已加进 [VPN 配置文件测试单](mac-test-vpn-file.md)和[网站与 IP 测试单](mac-test-sites.md)。

2026-12-27 · S4-02/03 [EX-INT-20 撤掉上次留下的临时路由](evidence/ex-int-20-clean-up-what-was-left.md)，决策见 [ADR-EX-INT-20](adr/ADR-EX-INT-20-clean-up-what-was-left.md)。用户的 Mac 上分流意外停止后留下 18 条临时路由，「检查并清理」只核对、不清理，只能重启。现在后台服务会逐条和内核核对，和记录完全一致的就撤掉；更新后旧服务清理不了时换新的。意外停止的触发原因还没有找到，日志已补上。20261227.1326 已安装，真机上不重启撤掉了全部 18 条，原 VPN 的路由没有变化；意外停止后自动撤掉还没有在真机上遇到，见[网站与 IP 测试单](mac-test-sites.md) 11k。

下一步：先看用户的真机结果。路由会话里旧的域名刷新入口已没有界面使用，单独清理。

2026-12-26 · S4-04/S5-04 [EX-UI-04 登录时自动打开并恢复](evidence/ex-ui-04-open-at-login.md)，决策见 [ADR-EX-UI-04](adr/ADR-EX-UI-04-open-at-login.md)。设置里新增一个默认关闭的开关。打开后，重启或重新登录时应用自动打开，并继续之前开着的分流或 VPN。注销、重启和关机不再被本应用的询问或清理挡住。离线测试和苹果 SDK 编译通过，没有打包安装，真机未执行，测试项已加进[网站与 IP 测试单](mac-test-sites.md)和 [VPN 配置文件测试单](mac-test-vpn-file.md)。

2026-12-26 · S4-04 P3 [EX-UI-03 “哪些流量走 VPN”一直看得到，开着时也能换](evidence/ex-ui-03-which-traffic-uses-the-vpn.md)，决策见 [ADR-EX-UI-03](adr/ADR-EX-UI-03-which-traffic-uses-the-vpn.md)。选“只有选中的走 VPN”时，没有配置文件就带用户去添加。分流开着时也能选，询问后先关闭再更换。离线测试通过，20261226.1050 已安装，两行在真机上一直可以操作。更换流程的真机测试未执行，测试项 A1～A3 已加进 [VPN 配置文件测试单](mac-test-vpn-file.md)。

2026-12-26 · S4-04 P3 [签名版真机测试](evidence/real-test-2026-12-26.md)：应用、网站和 IP 分流通过，当时的安装版是 20261226.0839，现在是 20261226.1050。Chrome 直连、其他程序走原 VPN、网站规则对所有程序生效、分别开关、关闭后恢复、更新后自动换用新的扩展和服务，都在真机上确认过。测试发现 7 个缺陷，都已修改，见 [ADR-EX-FLOW-16](adr/ADR-EX-FLOW-16-addresses-without-a-direct-route.md)、[17](adr/ADR-EX-FLOW-17-capacity-for-a-browser.md)、[18](adr/ADR-EX-FLOW-18-one-proxy-configuration.md) 和 [ADR-EX-INT-19](adr/ADR-EX-INT-19-broadcast-and-multicast-rows.md)。断开原 VPN、睡眠、换网络、用配置文件连接和卸载仍待真机；空闲时约占一个核的 5%，高于 1% 的目标，留作后续。

2026-12-26 · S4/S5-04 [DIST-UNINST-01 完整卸载、DIAG-SITE-01 查网站走哪条路](evidence/dist-uninst-01-diag-site-01.md)，决策见 [ADR-DIST-UNINST-01](adr/ADR-DIST-UNINST-01-uninstall.md) 和 [ADR-DIAG-SITE-01](adr/ADR-DIAG-SITE-01-which-way-a-site-goes.md)。“设置 → 高级”里可以一次移除 VPN 配置、网络扩展和后台服务，清单和连接默认保留。首页可以查一个网站现在走 VPN 还是直接连接，和清单不一致时直接说明。离线测试和苹果 SDK 编译通过，没有在真实系统上卸载过，测试项已加进 [VPN 配置文件测试单](mac-test-vpn-file.md)和[网站与 IP 测试单](mac-test-sites.md)。

2026-12-26 · S2/S3/S5 [MG-INFO-01 连接信息、DIST-LIC-01 开源许可](evidence/mg-info-01-dist-lic-01.md)，决策见 [ADR-MG-INFO-01](adr/ADR-MG-INFO-01-connection-info.md) 和 [ADR-DIST-LIC-01](adr/ADR-DIST-LIC-01-licenses-in-the-app.md)。用 .conf 或 .ovpn 连上后，首页显示服务器、时长和流量。设置里能看到编进应用的开源组件、许可全文和 OpenVPN 源码的地址。离线测试和苹果 SDK 编译通过，真机未执行，测试项已加进 [VPN 配置文件测试单](mac-test-vpn-file.md)。

2026-12-26 · S2/S3 [MG-IP6-01 用配置文件连接时处理 IPv6](evidence/mg-ip6-01-ipv6-in-a-connection.md)，决策见 [ADR-MG-IP6-01](adr/ADR-MG-IP6-01-ipv6-in-a-connection.md)。该走 VPN 的 IPv6 都进隧道，不再直接出去。VPN 支持 IPv6 就用，不支持就当场拒绝，程序改用 IPv4。WireGuard 和 OpenVPN、三种走法都一样。离线测试和苹果 SDK 编译通过，真机未执行，测试项已加进 [VPN 配置文件测试单](mac-test-vpn-file.md)。

2026-12-25 · S2/S3 [MG-RULE-01 用配置文件连接时按网站分流](evidence/mg-rule-01-sites-in-a-connection.md)，决策见 [ADR-MG-RULE-01](adr/ADR-MG-RULE-01-sites-in-a-connection.md)。用 .conf 或 .ovpn 连接时，清单里可以加网站，两种协议相同。扩展每分钟更新网站的地址，配置文件或服务器给的 DNS 只用来查清单里的网站。离线测试和苹果 SDK 编译通过，真机未执行，测试项已加进 [VPN 配置文件测试单](mac-test-vpn-file.md)。

2026-12-25 · S3 [OV-INT-01 正式版直接连接 OpenVPN](evidence/ov-int-01-openvpn-product.md)，决策见 [ADR-OV-INT-01](adr/ADR-OV-INT-01-openvpn-in-the-product.md)。.ovpn 和 .conf 用同一个入口添加，三种走法、重连和停止与 WireGuard 相同。账号和密码由应用自己的文件保存，不用钥匙串。真实协议已在本机回环地址上跑通，苹果 SDK 编译链接通过。签名、安装和真实服务器未执行。用户决定功能做完后统一真机测试，测试单是 [VPN 配置文件](mac-test-vpn-file.md)、[应用分流](mac-test-stage-2.md)和[网站与 IP](mac-test-sites.md)。

2026-12-24 · S4-04 P3 [EX-UI-02 正式版新界面和自动恢复](evidence/ex-ui-02-one-list-one-switch.md)，决策见 [ADR-EX-UI-02](adr/ADR-EX-UI-02-one-list-one-switch.md)。应用、网站和 IP 放在一份清单，一个总开关。开着时遇到睡眠、换网络或原 VPN 重连会自动重新核对并继续。诊断、组件和恢复检查放进“设置 → 高级”。流程测试在 Linux 通过，苹果 SDK 编译和真机界面未执行。后续依次是 OpenVPN、WireGuard 按域名和 IPv6。

2026-12-24 · S4-04 P2.3 [WG-INT-12 正式版直接连接 WireGuard](evidence/wg-int-12-wireguard-product.md)，决策见 [ADR-WG-INT-12](adr/ADR-WG-INT-12-wireguard-in-the-product.md)。导入 .conf 后点一次连接，可以只让选中的 IP 走 VPN、除选中的 IP 外都走 VPN，或只让选中的应用走 VPN，换网络和睡眠后自动继续。与应用分流共用一个扩展，构建时加 `--wireguard`。真实引擎已在 Linux 上跑通，苹果 SDK 编译、签名和真机连接未执行。按应用走 VPN 依靠系统识别应用，能否成立要在真机确认，实验列在证据末尾。后续依次是按域名走 VPN，再到 OpenVPN。

2026-12-24 · S4-04 P3 [EX-RULE-03 正式版的网站与 IP 分流](evidence/ex-rule-03-sites.md)，决策见 [ADR-EX-RULE-03](adr/ADR-EX-RULE-03-sites-in-the-service-session.md)。网站、IP 和应用可以一起开启、分别关闭。用户决定先合入 main，再在本机测试。已在 Linux 编译并通过测试，苹果 SDK 编译和真机未执行。

2026-12-24 · S4-04 P3 [EX-INT-18 更新应用后换用新的后台服务](adr/ADR-EX-INT-18-service-after-update.md)，并修正原生路由读取过严和停止原因不可见。已合入 main，未在 macOS 编译。

2026-12-24 · S4-04 P3 [EX-FLOW-15 停止前先确认直连路径](evidence/ex-flow-15-idle-path-check.md)。安静时段的连续失败先经同一地址确认直连，不通才停止分流。已合入 main，真机功能待验。源码和 Linux 离线测试完成，macOS 编译与真机未执行。

2026-12-24 · S4-04 P3 [EX-INT-15/16/17、EX-FLOW-14 降低采集与授权开销](evidence/ex-int-15-observation-cost.md)。原生读取路由表，一批地址共用一次前后核对，需要地址时立即通知，网络有变化才重新采集。按应用分流的提速批次，已合入 main，真机功能待验。源码和 Linux 离线测试完成，macOS 编译与真机未执行。

2026-12-24 · S4-04 P3 [EX-FLOW-13 使用中的连接不被误停](evidence/ex-flow-13-active-flows.md)。修正 2 处中断：长连接仍在传数据时因后台连接失败而停止会话、一个 UDP 套接字联系第 9 个对端时整条流失败。源码和 Linux 离线测试完成。macOS 编译、签名和真机未执行，0641 正式包不含此修正。

2026-12-24 · S4-04 P3 [EX-FLOW-12 转发稳定性修正](evidence/ex-flow-12-relay-stability.md)。修正 5 处会中断正常使用的问题：应用关闭 UDP 后空转、地址用满结束会话、TCP 未连通就报已连接、安静连接 75 秒被关、慢 UDP 端点拖住其他端点。源码和 Linux 离线测试完成。macOS 编译、签名和真机未执行，0641 正式包不含此修正。

2026-12-24 · [EX-FLOW-11 单应用交付](evidence/ex-flow-11-single-product.md)。VPN Splitter 使用内嵌签名后台服务，不再依赖单独的终端执行器、手动切换网卡模式或固定试验时长。0641 已公证安装、获准并通过同目标公网对照，Chrome 在超过两分钟后仍直连，关闭后恢复原 VPN，作用域记录归零。睡眠、跨厂商和长期稳定性仍待验。以下版本信息按当时实现保留。

2026-12-24 · S4-04 P3 [EX-FLOW-10 单网卡直连与失败保护](evidence/ex-flow-10-direct-path.md)。TrialV6 在接管前检查物理网卡选路和公网握手，连续失败后自动停止。独立签名执行器支持显式确认的按需网卡作用域 /32 验证。相同目标的两个 TCP 套接字已观察到 VPN 和物理网卡各自的本地源地址及撤销恢复。Chrome 访问 ifconfig.me 的公网 IPv4 与同目标物理网卡对照一致、不同于原 VPN，停止后恢复。api.ipify.org 仍显示原 VPN。修订版减少局部超时误停，并预留清理时间。多目标覆盖、UDP 公网出口及长期使用待验。

2026-12-24 · S4-04 P3 [EX-FLOW-09 清单内应用分组](evidence/ex-flow-09-application-groups.md)。V5 内部版支持直连和原网络两组，交换后重新确认，按组件显示命中和直连回包。两款应用的本机签名与合成决策通过。未选程序保持系统路径，全局反向继续只读。双出口与停止恢复仍待现场验证。

2026-12-24 · S4-04 P3 [EX-FLOW-08 反向分流核对](evidence/ex-flow-08-per-app-inspection.md)。External 预览及应用直连内部版可只读检查当前路径和系统规则范围。本机 7 个主程序、54 个工具条件通过内存读回。主程序可能带入额外工具。第三方全局 VPN 仍不能保证未选应用直连，反向执行、自有配置部署和双出口均待现场验证。

2026-12-24 · S4-04 P3 [EX-FLOW-07 通用组件选择](evidence/ex-flow-07-application-components.md)。V4 取代 Chrome 执行特例，按应用扫描、关键词筛选、逐项确认，运行时按签名标识和指纹匹配、分组件计数。七款本机应用清单只读核验通过。反向模式仅预览，实际公网出口与恢复待现场验收。

2026-12-24 · S4-04 P3 [EX-FLOW-06 Chrome 内置助手匹配修复](evidence/ex-flow-06-browser-trial.md#chrome-内置助手匹配修复)。一条 Chrome 规则可核对普通与 Aperitif 两种助手。本机只读匹配和 V3 签名构建通过。多个角色可复用同一助手。完整安装、真实连接出口及停止恢复待现场验证。

2026-12-24 · S4-04 P3 [EX-FLOW-06 扩展授权补办](evidence/ex-flow-06-browser-trial.md#错过扩展授权后重新配置)。应用设置提供刷新状态、打开系统设置和重新申请。开启前确认当前版本扩展已启用，现场授权与真实出口仍待验证。

2026-12-24 · S4-04 P3 [EX-FLOW-06 选择器与授权交互修复](evidence/ex-flow-06-browser-trial.md#应用选择器与授权交互修复)。本机已验证应用列表可读取并呈现，等待授权可取消，已取消的回调不会启动会话。内部 Developer ID 构建通过，系统授权、真实出口和停止恢复待现场验证。

2026-12-23 · S4-04 P3 [EX-FLOW-06 启动修复](evidence/ex-flow-06-browser-trial.md#启动修复)。停用启动崩溃的 `20261221.1343`。修复菜单栏重复回写后，`20261223.0510` 已通过签名构建、离线回归和本机两次开窗检查。公证安装、扩展授权与应用真实出口分别核验。

2026-12-21 · S4-04 P3 [EX-FLOW-06 浏览器对照试用](evidence/ex-flow-06-browser-trial.md)。已支持精确核对 Chrome 与当前版本的网络助手、创建独立试用方案及授权前检查。主程序和扩展已重新签名构建，开发机应用身份及 VPN 路径只读核对通过。日常控制版保留，等待真实出口对照。

2026-12-21 · **P3 按应用直连优先**。按用户决定，第三方 VPN 下选中应用直连优先于 P2.3 WireGuard 现场验证和其余产品整合。[EX-FLOW-05](evidence/ex-flow-05-application-session.md) 已将主窗口与透明代理扩展直接接通。仅内部签名构建可发起验证，应用间公网出口、第三方限制与实际停止恢复待验。日常试用仍使用已安装的构建号 6。[调整后的顺序](product-integration-plan.md)和[接入决策](adr/ADR-EX-FLOW-05-application-session.md)。

### P2.5 交付记录

2026-12-21 · S4-04 [P2.5 原生 SwiftUI 改造](evidence/s4-04-consumer-swiftui.md)已完成签名构建、离屏检查和离线回归。日常入口更新到控制版构建号 6，内部候选构建号 7 同步使用新版窗口。应用目前仅保存。P2.3 现场测试仍未执行，P3 需要独立验证，安装、真实出口和恢复门槛保持不变。

### P2.5 之前的整合记录

2026-12-21 · S4-04 [P2 统一运行候选](evidence/s4-04-unified-runtime.md)已将 P1 窗口、WireGuard Packet Tunnel 和认证 Helper 编入同一个内部候选包。开发签名、静态身份核查及离线回归已通过。用户选择暂不改系统，P2.3 的安装授权、真实出口和停止恢复未执行。构建号 4 继续用于试用，应用规则仍仅保存。

2026-12-21 · S4-04 P0/P1 [统一规则窗口及打包核查](evidence/s4-04-unified-rules.md)。控制版构建号 4 继续作为唯一试用入口。已能在一个窗口选择已有 VPN 或 WireGuard 草稿，分别编辑、保存和交换规则。应用只保存，WireGuard 只做离线范围检查。下一步按 P2 验证候选身份、旧版隔离及单会话控制。统一签名宿主、VPN 实际出口和恢复均未验收。

2026-12-21 · S4-04 [产品统一与整合实施计划](product-integration-plan.md)已完成现状盘点。接下来先验证主程序与 Helper、Packet Tunnel 的签名兼容性，同步在新版窗口按连接方式区分规则方向。保留 External 优先顺序和现有试用入口。统一包、WireGuard 真实出口和按应用公网直连均待验收。[ADR-020](adr/ADR-020-unified-product-host.md) 仍为提案。

### 历史进度与证据

更新：2026-10-18 / External MVP 关闭与 WG 真机闭环推进：GUI 幻影小窗修复（defaultSize+唤醒 frame 自愈+禁用 frame 恢复，真机验证待做）、EX-FLOW-04 前置分桶计数 [ADR-EX-FLOW-04](adr/ADR-EX-FLOW-04-hostname-bucketing.md) 已立、churn 采样工具入库、[真机运行手册](external-mvp-closure-runbook.md) 落地、WG 签名构建链已通（go1.27.1 本地 SDK + Signing.local.xcconfig=team V6M88BQG7C + development profile 已拉取，`provider-build --sign` PASS；剩余：安装/批准扩展与真实隧道测试）。同日早前：新增 EX-RULE-02 GEOIP 归属规则规划（ADR-EX-RULE-02，Proposed，未实现）。此前 2026-10-15 / EX-INT-09 VPN 隔离守卫真机断开/重连自动隔离闭环通过；EX-INT-03B 协议 v2 真机 XPC 往返与受控 route-trial 闭环通过；FLOW-02 TCP DIRECT relay 数据面真机样本通过。按用户重新确认的业务优先级，**External 第三方 VPN 分流成为当前主线，OpenVPN 降为后续 Backlog，WireGuard 保留已有基本链路成果、暂不抢 External 主线**。排队调整见 [ADR-EX-INT-01](adr/ADR-EX-INT-01-external-first.md)，不修改 S0–S5 验收标准或 v0.1 能力范围。

2026-12-18 · S4-04 产品试用从签名控制版进入。WireGuard 签名构建明确标注「WireGuard 联调」。下一阶段先让同一主窗口按连接方式显示可执行的规则和启停状态，再验证如何由同一个安装包承载经验证的运行组件。常规应用规则的执行仍以同一目的地的应用对照、真实出口及停止恢复为验收依据。见[试用入口](evidence/ex-ui-01-consumer-window.md#给试用者)。

2026-12-17 · [EX-FLOW-04A + WG-INT-11](evidence/ex-flow-04a-wg-int-11.md) 已加入单应用实验导出、五类来源计数、首条命中和缺失主机名计数，以及控制版 WireGuard 配置草稿范围检查。控制版已签名，Flow 与 WireGuard 的本次扩展均为无签名构建。当前先验证离线范围，匹配的签名描述文件到位后再安排应用真实出口与 WireGuard 连接验证。

2026-12-17 · [EX-UI-01 分流窗口](evidence/ex-ui-01-consumer-window.md) 交付同屏规则编辑与启停、控制版自动只读检测、规则文件交换和独立 WireGuard 配置结构导入。辅助服务重新核对和显式确认仍保留。已签出持续试用控制版，未替换旧安装。下一步先核对新窗口授权、单目标和域名实际出口及撤销。应用公网直连与 WireGuard 真实连接继续单独验收。

2026-12-16 · [EX-INT-14 分段默认路由与持续试用版](evidence/ex-int-14-segmented-default.md) 已在同一类现场快照上从拒绝推进到 100/100 个窗口可识别、60/60 次目标及网关 GET 通过。本机已签出 Release 持续控制版，未安装或应用。下一步由用户先验一条 IPv4 例外、VPN 对照和停止后恢复，暂缓睡眠、切网和两小时实测。Flow 守卫继续限定在原两种形态。

2026-12-16 · [EX-INT-13 对照与持续会话复验](evidence/ex-int-13-observation-parity.md) 完成原生只读对照工具、桥接地址与邻居采样修复、Flow TCP 退出修复及受控时钟回放。现场仅有一个非作用域 /1，仍拒绝 unsupportedTopology。接下来需在已授权且形态受支持的隔离环境验证真实 DNS 轮换、多目标撤销、睡醒切网和常驻资源，并在同一签名上下文对照自有及争用行。原生读取尚未替换生产采集器。

2026-12-16 · [EX-INT-12](adr/ADR-EX-INT-12-refresh-and-observation.md) 已修复持续会话的回执复用、域名刷新复核与容量回填，并优化快照、规则编译和 Flow 匹配。[离线回归和本机只读测量](evidence/ex-int-12-refresh-performance.md)已完成。优先在隔离环境验证受控 DNS 轮换、同键回归、多目标撤销、睡眠切网与两小时资源曲线。尚未验收新版签名安装或 VPN 吞吐。

| 项目 | 当前能力与边界 |
| --- | --- |
| EX-INT-01 / 02 只读路径 | 已有用户报告的执行器原生构建、inspect 和原生 GET probe 通过；界面中的检测仍只读，不等于真实双出口验收 |
| EX-INT-02 前台候选 | 旧 ADD 回包超时及残留已人工恢复；FIX-08 的前两次复验分别在写入前网络变化、活动期观察失败处保守停止。第三次单目标短时实验取得 ADD ACK/readback，正常回车停止后 DELETE 阶段无内核错误、零回执、快照不变；独立查询目标回 `utun8`、用户审计零残留。该样本的正常自动撤销门槛通过；60 秒到期、真实双出口、异常/切网/睡眠及 Helper 路径仍待验收 |
| EX-INT-03A/03B | 规则方案管理与认证 Helper/应用内有限会话已接线；03A 用户反馈通过。两线已统一为协议 schema=2 + .v2 服务名（ADR-EX-INT-06），v2 构建真机回归已通过：hello+status idle/none、Recovery noRecovery、受控 route-trial（GUI → 认证 Helper → ADD → 内核读回 → 自动撤销 → 零残留审计）全链路真机通过，见 [协议 v2 真机证据](evidence/ex-int-03b-protocol-v2-realmachine.md)；此前 `unavailable` 阻塞点（协议代际不匹配）正式闭环，真实双出口流量对照亦已通过（[双出口证据](evidence/ex-int-03b-route-trial-dual-egress.md)：目标出口切到物理宽带、对照保持 VPN、60 秒到期自动撤销零残留）；sustained 长会话亦在 v2 当前构建真机通过（[sustained 真机证据](evidence/ex-int-03b-sustained-realmachine.md)：约 125 秒持续双出口、手动停止 DELETE、noRecovery；观察到一次瞬时 targetPath fail-closed 零写入拒绝）。边界：sustained 仅分钟级样本、route_trial 仍为编译时显式开关且默认禁用 |
| EX-INT-03C / EX-INT-10 | Rule V2：方案可保存 IP-CIDR、DOMAIN、DOMAIN-SUFFIX、DOMAIN-KEYWORD、APPLICATION；旧 v1 迁移为 IP-CIDR。EX-INT-10 已实现域名路由解析（ADR-EX-INT-10）：Helper prepare 时经系统 resolver 把 DOMAIN/DOMAIN-SUFFIX（仅 apex）展开为 /32 直连提案并标注来源域名，解析失败/fake-ip/保留段整体拒绝，sustained 会话每 60 秒后台重解析并 diff 增删自有路由；DOMAIN-KEYWORD/APPLICATION 仍整体拒绝。**真机已通过**（[EX-INT-10 域名路由真机证据](evidence/ex-int-10-route-domain-realmachine.md)：DOMAIN ifconfig.me 经 Helper 解析为 /32、现场确认、双出口跨过 60 秒重解析、停止 DELETE、noRecovery；边界验证补全：解析失败整体拒绝、DOMAIN-SUFFIX apex 多 A 记录、普通 DOMAIN 全链路均 PASS）；边界：单域名 >8 条 A 记录截断与解析漂移（refresh diff 实际增删）的真机触发未覆盖 |
| EX-RULE-02 GEOIP 归属规则 | 旧方案（展开成路由）没有实现，由 [ADR-RULE-GEO-01](adr/ADR-RULE-GEO-01-regions.md) 取代并完成代码（2026-12-27）；离线测试和 unsigned 编译通过，**真机未验证** |
| EX-INT-03D | Helper 协议新增恢复审计/清除动作；GUI 可只读核查候选数，仅在一次零残留审计后开放二次新鲜核查并清除本工具 marker。永不从 marker 重建删除权，也无 GUI 强删路由 |
| EX-FLOW-01A–03 | first-match 核心 + pass-through provider + App/.systemextension + 显式控制器 + 脱敏报告桥。FLOW-02 TCP 与 FLOW-03 UDP DIRECT relay 数据面均实现并有真机样本（LAN 目标双向往返通过；互联网 DIRECT 在 StrongVPN kill switch 下 fail-closed，与路由层 route-trial 形成能力分工）；DNS 目的端口 53 经 excludedNetworkRules 在拦截层排除并真机确认。见 [FLOW-02 证据](evidence/ex-flow-02-realmachine.md)、[FLOW-03 UDP 证据](evidence/ex-flow-03-udp-relay-realmachine.md) 与 ADR-EX-FLOW-02/03。hostname 缺失主因已定性（[分析](evidence/ex-flow-hostname-missing-analysis.md)：connect-by-IP 应用结构性 nil，缺失=少命中不误命中；分布级受控实验留作 EX-FLOW-04，前置分桶计数 ADR）；睡眠/切网中途行为未验 |
| EX-INT-07 / 08 / 09 | VPN 健康 watchdog（只读）、relay 热暂停（fail-closed，两个有界动词）、VPN 隔离守卫（断开自动暂停 + 假在线双路探测 + 恢复自动解除）均已真机验证，见 [07](evidence/ex-int-07-vpn-watchdog.md)/[08](evidence/ex-int-08-watchdog-response.md)/[09](evidence/ex-int-09-isolation-guard.md) 证据。边界：守卫需 Flow Probe App 保持运行、睡眠不工作、vpnPathDead 路径仅单测覆盖、Route 侧不做隔离 |
| External UI | EX-UI-01 已将概览、规则与分流会话合并，左侧连接和设置，更多菜单保留诊断、恢复与 Flow 实验。应用选择仅保存显示名和签名标识 |
| 持续 IP 试用 | 用户确认优先交付实际试用；显式 sustained 签名候选取消 60 秒活动上限，保留心跳/身份/网络变化撤销。原实验入口仍限时；见 [试用证据](evidence/ex-int-03b-sustained-preview.md)及 ADR-EX-INT-05，非完整发行稳定性通过 |
| External 下一主线 | 协议 v2 整合与真机回归、route-trial 真实双出口对照、sustained 长会话真机、FLOW-02/03 relay 数据面（TCP+UDP）与隔离守卫、DNS 拦截层排除已完成。关键结论：互联网 DIRECT 在 StrongVPN kill switch 下只能走内核路由层（Helper route-trial），Flow 接口绑定层受限。剩余验收：Flow 睡眠/切网样本、EX-FLOW-04 hostname 可见率分桶受控实验（定性分析已完成，前置分桶计数 [ADR-EX-FLOW-04](adr/ADR-EX-FLOW-04-hostname-bucketing.md) 已立、schema v2 已在 EX-FLOW-04A 离线实现，实际分布待测）、route-trial/sustained 多目标与切网中途撤销样本、分钟级以上稳定性（已达小时级：run1 4.5 分钟被 churn 误杀 → ADR-EX-INT-11 豁免修复 → run2 30 分钟 / run3 65 分钟真实 VPN 断开正确 fail-closed / run4 117 分钟疑似睡眠前网络调整正确 fail-closed，详见 ex-int-10-route-domain-realmachine.md；churn 压测采样工具 [sample-neighbor-churn.py](../tools/external/sample-neighbor-churn.py) 已入库，压测样本与睡眠/切网中途样本仍缺；GUI 幻影小窗缺陷已修（WindowGroup defaultSize + 唤醒 frame 自愈 + 禁用 frame 恢复，真机显示器睡眠验证待做）；真机实验协议见 [external-mvp-closure-runbook](external-mvp-closure-runbook.md)）；之后回到 WireGuard 真机闭环（离线准备：go1.27.1 本地 SDK + Signing.local.xcconfig 已就位，缺 Xcode development profile 与系统批准），OpenVPN 最后 |
| OpenVPN | [OV-INT-01](evidence/ov-int-01-openvpn-product.md) 代码完成，编译和本机协议测试通过；签名和真机未执行 |
| WireGuard 暂存 | WG-INT-10 + FIX-01 已有正式集成 unsigned USER_REPORTED PASS；运行/签名/双出口/独立恢复仍未验收，暂不催办签名或重建 |
| LocalDev | LD-03B 及用户原操作/数据保留；本批不修改其 UI、凭据权限或草稿格式 |
| S0 | 原 D 直连、V 保持 VPN 和路径恢复样本保留；不要求为 EX-INT-01 重做手工写路由实验 |

EX-INT-01 使用 `/bin/bash dev.sh external-run` 打开独立、仅本机 ad-hoc 的只读应用；不是原 `run` 的 LocalDev，也不包含 Network Extension/Helper。`external-build` 只编译，`external-test` 运行离线回归；不需要 Go、开发证书、VPN 配置密钥或管理员权限。不自动采集，用户按检测按钮后才读系统状态。

本批的实际实现和测试边界见 [External 开发入口](external-development.md)与 [EX-INT-01 证据](evidence/ex-int-01-discovery-preview.md)。**显示“拟增加”仍为 NOT_APPLIED，尚未形成应用内可用的第三方 VPN 分流。** 不把路由模式、接口名或 PolicyCore 计算通过当作实际出口、加密或厂商兼容证明。

**02 新增的是前台工程执行器，不是预览按钮解锁。** `external-executor-build` 只编译，`external-execution-test` 只做离线测试。真正 apply 需要另行现场授权、管理员前台及 APPLY 确认；最多 8 个 /24–/32 结果、60 秒不续租。异常/不确定时保留恢复标记，不从旧标记重建删除权；BSD compare/delete 竞争与崩溃恢复仍有边界。见 [运行说明](external-execution.md)、[02 ADR](adr/ADR-EX-INT-02-foreground-route-lease.md)及 [02 证据](evidence/ex-int-02-foreground-route-lease.md)。

External 首轮保持原规范：兼容的路由型全局 VPN + 指定 IPv4 DIRECT 例外；不是默认直连 Include，不是按应用/进程，不改原客户端认证/配置/进程/默认路由/DNS。当前预览拒绝多物理路径、多隧道、格式未知、同级或更具体路由冲突及保护范围重叠；已有直连条目也不认领、不删除。后续必须验证原 VPN 保持、指定目标直连及停止后无无法解释的残留。

已有 [WG 原生构建证据](evidence/wg-int-10-user-native-build.md)、[FIX-01](evidence/wg-int-10-fix-01-build-blockers.md)、[WG-INT-10](evidence/wg-int-10-provider-runtime.md)、[S0 样本](evidence/s0-single-target-user-result.md)与 [需求规范](requirements-v0.1.md)保留。下面的阶段退出条件是验收约束，不再作为禁止提前开展 External 开发的排队锁。main 统一非强制交付，不发更新 ZIP，不删除本机缓存、锁或历史证据。

EX-INT-03A 继续使用 `external-run`，不增加另一套运行命令。启动只自动载入本机规则文件；网络检测仍需按钮触发。规则文件只含名称、UUID、版本、类型化 IP/域名/应用选择器及停用状态，不含网关/接口快照、密钥、回执或权限。详见 [03A 存储决策](adr/ADR-EX-INT-03A-profile-workspace.md)与[代码/验证证据](evidence/ex-int-03a-profile-workspace.md)。原 LocalDev、前台执行器与恢复标记保持不变。

EX-INT-03B 为既有页面增加 Helper 操作面板，普通 `external-run` 仍是不能授权的 ad-hoc 预览。`external-helper-test` 仅离线验证，`external-helper-build` 构建独立控制 App 和内嵌 Helper，默认不授权、不安装、不运行。只有显式本机身份签名并经系统批准后才能连接；真实写入另需编译时 route-trial 选择和每次提案确认。见 [Helper 操作](external-helper.md)、[03B 决策](adr/ADR-EX-INT-03B-authenticated-helper.md)和[本轮证据](evidence/ex-int-03b-authenticated-helper.md)。旧恢复标记不会被注册、连接或构建清除。

## 1. 执行规则

原 S0 -> S1 -> S2 -> S3 -> S4 -> S5 的开发排队由 ADR-EX-INT-01 及后续用户优先级调整：先把 External 做到基本可用；WireGuard 保留现有成果、在 External MVP 后补最小真机闭环；OpenVPN 于 2026-12-25 按用户要求恢复，见 ADR-OV-INT-01。S0–S5 任务编号与退出条件保留，不同时开发三个完整运行后端。可按 ADR-007 并行做不依赖后端的 LocalDev 界面、配置管理、规则编辑、纯逻辑测试、文档和合成配置，不绕过阶段的事实门槛。

每个实现 PR 只覆盖一个可验证问题，引用任务编号、需求编号和测试 ID，说明改变的能力、风险、回滚与未执行测试。提交源码不等于完成任务；阶段关闭需要证据。

阻碍是外部条件时标记 BLOCKED，列明缺少的环境/凭据/能力。不得为了继续画界面而把关键验证标记完成，也不得要求将秘密上传公共仓库。

## 2. S0：真实场景与 External 小验证

目标：先确认项目对原 VM+VPN+gost 工作流有实际价值；不构建完整 External 产品。

| 任务 | 交付 | 依赖/验收 |
| --- | --- | --- |
| S0-01 | 场景基线：原应用、访问目标、期望出口、原组合承担的功能 | 使用 evidence 模板；敏感数据本地保存 |
| S0-02 | VPN 前后接口/路由/DNS 脱敏差异，物理和隧道候选 | T-E01、T-E04；不知道就明确 unknown |
| S0-03 | 经授权对一个受控目标做 DIRECT 例外并撤销 | T-E02、T-E03、T-E11；双出口证据 |
| S0-04 | 记录 Managed 配置能否等价替代原登录/访问、External 价值结论 | T-U08 场景初判；不等同最终替代验收 |

进入条件：有测试 Mac、原客户端和可控测试目标。结构分析可用脱敏配置；连通性必须用本机有效配置。

退出条件：S0 报告给出可复现的兼容结论和安全撤销结果。若没有支持样本或官方客户端不可替代而 External 不可用，暂停完整三模式 v0.1 承诺；可以继续 Managed 原型，但需明确范围并记录 ADR。

## 3. S1：签名最小工程、PolicyCore 与 WireGuard

| 任务 | 交付 | 依赖/验收 |
| --- | --- | --- |
| S1-01 | 最小 App + Packet Tunnel System Extension；固定工具链清单 | S0 场景；T-U01、T-U06 初验 |
| S1-02 | **IN PROGRESS**：已有 IPv4 类型、first-match、CIDR、能力拒绝、基础设施/peer 检查；[T-P10 实测](evidence/s1-tp10-tests.md) | T-P01–P03、P07–P10 纯逻辑覆盖；Mac 原生、P08 运行态与执行适配待验 |
| S1-03 | WireGuard 导入、Keychain 边界、固定依赖 revision 与许可记录 | WG-01/03/06、T-W06、T-U04 |
| S1-04 | WireGuardKit 设置适配点及最小补丁；协议/系统路由分离 | T-W01–W05、W10 |
| S1-05 | Include/Bypass、基础设施例外、enforceRoutes 比较与实际出口证据 | T-W02、W03、W08 |
| S1-06 | ADR-002：target、entitlement、网络设置适配点、可复制构建步骤 | 上述测试；无开发绕过的发行样例 |

退出条件：在正常安全设置的 arm64 Mac 启动扩展并完成受控 WireGuard 双出口测试；协议 AllowedIPs 不被分流规则偷偷改写；失败和停止路径基本可用。无签名编译不能满足 S1。

本阶段不要求完整规则编辑器、自动更新、多 peer 全覆盖或 OpenVPN UI。先做可验证的最小交互。

## 4. S2：DNS 与受限域名

| 任务 | 交付 | 依赖/验收 |
| --- | --- | --- |
| S2-01 | DNSPlan、Include/Bypass resolver 行为记录 | S1；T-D01–D03、D10 |
| S2-02 | 精确 DOMAIN 的可验证名称映射、有效期、来源和资源上限 | T-D04、D05、D11、D12 |
| S2-03 | 共享地址冲突、CIDR 组合后缀、IPv6/加密 DNS/缓存限制 UI | T-P04–P06、P11、T-D06–D09 |
| S2-04 | ADR-003：名称解析接口、TTL 更新办法、能力等级、关闭条件 | T-D01–D12；编译性能基线 |

退出条件：声明范围内的 DNS-derived 行为与失效处理正确；能在 UI 中展示而不是隐藏无法覆盖的情况。任意公网后缀的自动子域发现和严格域名隔离不是本阶段任务。

如果系统解析接口无法支持可靠自动映射，不把手动快照冒充完整 DOMAIN；该目标标 BLOCKED，调整范围须新 ADR，不能仅关掉功能后声称完整 v0.1 已满足。

## 5. S3：OpenVPN Managed

状态：S3-01～03、05 的代码和文档已完成，S3-04 完成离线部分，见 [OV-INT-01](evidence/ov-int-01-openvpn-product.md)。退出条件里的真实配置认证和访问未执行，S3 没有关闭。S3-05 的决策记录为 ADR-OV-INT-01。

| 任务 | 交付 | 依赖/验收 |
| --- | --- | --- |
| S3-01 | OpenVPN 3 固定 revision、MPL 路径许可审查、C++ 构建清单 | 许可通过后才能作为发行依赖 |
| S3-02 | ObjC++/C 桥与 NE 包通道最小集成 | T-O01、O08；无第二个独立 utun |
| S3-03 | 导入白名单、认证状态、服务器配置提案与本地审核 | T-O02–O07 |
| S3-04 | 同一 PolicyPlan 的 Include/Bypass/DNS 回归和兼容矩阵 | T-O01–O08、复用 T-D 相关测试 |
| S3-05 | ADR-004：核心选择、桥接/线程/包通道、支持选项和依赖补丁 | 真实测试配置与证据，秘密不入库 |

退出条件：常见目标配置真实认证与访问成功；默认路由可受本地策略控制而不破坏必要 DNS/地址；不支持认证/指令给出可操作错误。CLI 能连接不能代替扩展集成测试。

## 6. S4：External 工程化与统一产品

| 任务 | 交付 | 依赖/验收 |
| --- | --- | --- |
| S4-01 | NetworkDiscovery、epoch 和兼容能力状态 | S0 证据；T-E01、E04、E05、E09 |
| S4-02 | SMAppService Helper、身份验证、结构化计划与有限租约 | T-E06、E08、E10、T-U01 |
| S4-03 | 事务日志、崩溃/争用恢复、动态域名例外回归 | T-E02、E03、E06–E12 |
| S4-04 | 三模式共享配置/规则/DNS/诊断界面；更新/退出一致性 | T-U02–U05、U09 |
| S4-05 | ADR-005：可支持 External 样本、系统版本、路由 API、风险和熔断参数 | 全部 T-E 及资源测量 |

退出条件：至少一个真实路由型 VPN 样本完成 Bypass 与稳定性测试；只撤销安全自有修改；没有持续路由争用；默认不改第三方 DNS。仍以受限实验性发布，不将测试结果推广到所有 VPN。

## 7. S5：发行与最终验收

| 任务 | 交付 | 依赖/验收 |
| --- | --- | --- |
| S5-01 | 完整需求/测试追踪报告，未解决问题分级 | 所有强制测试有证据 |
| S5-02 | 连接/重连/睡醒/切网循环和故障测试，性能对照 | 测试计划第 10 节 |
| S5-03 | Developer ID、公证、DMG、许可与版本清单 | T-U06；正常安全设置 |
| S5-04 | 升级/退出/卸载/重新安装流程与说明 | T-U07、T-E11 |
| S5-05 | 使用者原 VM+VPN+gost 场景最终替代验收 | T-U08，所有实际业务目标 |
| S5-06 | v0.1 发布说明：支持环境、能力、IPv6/断线/域名限制 | 所有阻断项清零或经 ADR 调整范围 |

未完成 S5 前可以发布明确标注范围的 preview，不能用预览包宣称三路方案已全部生产可用。

## 8. 开发前外部资源清单

测试 Mac、开发/发行签名账号与相应权限、有效 WireGuard/OpenVPN 配置、原 VPN 客户端、受控访问目标、可控制 DNS 记录的环境、必要时有线网络。它们是执行条件，不是已具备事实。

脱敏材料用于理解结构，不足以握手；有效密钥、证书私钥和密码留在测试机。缺少材料时先做相应纯逻辑/模拟任务，并在阶段报告写 BLOCKED，不在公开 Issue 催交秘密。

## 9. Definition of Done

一个任务完成需代码/文档一致、测试可重复、错误/权限/恢复路径覆盖、无秘密、依赖许可记录齐全、诊断可解释、未测项明确。影响系统网络的变更额外提供前后状态及撤销证据。

新依赖、数据面机制、默认出口、DNS 隐私行为或保证等级变化必须先更新 ADR。当前可执行项：先把 External Route/Flow Bypass、恢复和实际场景做到基本可用；WG 原生构建成功证据保留，External MVP 后补最小真机闭环；OpenVPN 代码已完成，待统一真机测试。不以 LocalDev 完善或组件数量代替实际双出口。签名与公证已有本机构建记录，真实隧道与发行验收仍各自取证。S0 收尾独立保留，不要求重做已完成单目标实验。不 Fork 整个参考应用，不以本批构建通过宣告 S1–S5 通过。

## main 工作流与 S1-01 交付

PR #3 与 #2 已保留历史合并；本地统一使用 main。见 [构建操作](s1-01-build.md)、[ADR-002 草案](adr/ADR-002-signing-spike.md) 与 [本轮证据](evidence/s1-01-scaffold.md)。删除工作分支不删除证据，也不把 NOT RUN 升级为 PASS。不要重跑已完成的 S0 手工实验来替代 S1 构建；需要签名账号的部分在用户本机进行。
