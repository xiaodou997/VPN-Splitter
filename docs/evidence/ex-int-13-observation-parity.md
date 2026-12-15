# EX-INT-13　原生路由对照、持续刷新与中继撤销

2026-12-16 · 起点 8a9fe61 · Apple M1 Max arm64 · macOS 27.2.1 (26B131) · Xcode 27.2 / Swift 6.4.2。决策见 [ADR-EX-INT-13](../adr/ADR-EX-INT-13-observation-parity.md)。本批真实网络操作仅限本机只读采集。未请求外部目标、发起 DNS 实验、安装 Helper、改动系统路由或 DNS。

## 现场判定　BLOCKED

当前采集到一个非作用域 /0 和一个非作用域 /1。隧道上另有更具体的 IPv4 前缀。额外只读区间合并显示，来自同一隧道、单一下一跳的 26 个可用非作用域网关前缀仍留下两处缺口。其中一处的首地址不属于当前排除的保留段，缺口也不精确等于已确认的物理 LAN。不能把整个集合认定为两个半默认路由。ExternalPlanner 在最终 100 个窗口均返回 unsupportedTopology，没有修改兼容判定。

本机也未发现已部署的控制 App 或已加载的 v2 Helper。尚缺现场隔离授权、受控域名及可中断网络的时段。签名安装、真实 DNS 漂移、多目标双出口、睡醒切网、两小时实际资源曲线、互联网 Flow 与吞吐均为 NOT RUN。下一步先验证一个符合现有拓扑合同的隔离环境，或单独研究碎片化默认路由的例外范围与归属证明。不得因工具计数相等打开执行权限。

## 同一采集上下文的对照

[RouteAudit](../../tools/external/RouteAudit) 是独立开发工具。读取顺序为正式完整快照、两次 NET_RT_DUMP2 解码、再次正式完整快照。两侧正式路由集合不一致或内部快照变化时单列 changed。比较前缀、网关或链路地址、接口、完整标志与过期状态。即使 epoch 相同，原始行有差异也记作 mismatch。格式未知、读取失败和重复原始行均不算通过。协议克隆的显示过滤与 epoch 豁免分开，参见 [Apple 的 netstat 输出规则](https://github.com/apple-oss-distributions/network_cmds/blob/main/netstat.tproj/route.c)。

最终 Release 100 个窗口，equal 100、changed 0、mismatch 0、epochMismatch 0，无采集失败。每个窗口最多 56 条记录，54 个紧凑或空掩码。末帧有 10 条 scoped、26 条带过期标记。**精确邻居模式、PROTO2、拒绝或黑洞、隐藏协议克隆都未在此视角实测覆盖。** 单独的原生路由双读及解码 P95 2.94 ms，未包含系统配置和网卡采集。

### 完整快照对照

另在临时目录将本提交 ExternalSystemSnapshot.swift 的只读类型改名为 ExperimentalSnapshotReader，仅将两处 ExternalRouteTable.parseDiagnosing(readRoutes()) 改为 NativeTable.read().rows。该临时类型与独立工具 NativeTable 同编译，链接同一版 Release ExternalCore / PolicyCore。没有改产品入口或增加生产切换开关。

在后台任务内按「正式 → 临时 → 正式」重复，逐轮比较原始路由、接口、物理路径集合和已观察 DNS 集合，忽略快照 UUID 和采集时间。每组预热 10 次，正式 100 次，计时用单调时钟，P95 取第 95 项。三组均无字段差异、无变化窗口。

| 组别 | 现行 P50 / P95 毫秒 | 原生候选 P50 / P95 毫秒 |
|---|---:|---:|
| 1 | 24.40 / 28.08 | 6.78 / 8.59 |
| 2 | 24.14 / 26.38 | 6.78 / 8.36 |
| 3 | 23.95 / 27.77 | 6.72 / 8.35 |

三组 P95 中位数之比约 3.32 倍。这个实验仅反映当前机器与可见表，未验证特权进程中的可见性与常驻资源。产品继续使用 netstat 双读，不能把实验提速算成已交付的应用或 VPN 吞吐提升。

### 不同采集视角与故障修正

- 同一轮 100 个窗口前后的直接 shell 管道各读到 95 行、49 条 scoped 和 11 条精确邻居行。工具进程启动子命令及自身原生读取均为 56 行、10 条 scoped、0 条精确邻居行。差异原因尚未证明。不能把两个视角混算，也不能据此推定 Helper 所见。
- 直接管道起初以 gateway 拒绝。实测桥接条目使用点分的六段链路地址。现仅为 UHLWI、UHLWIi、UHLWbI 接受这种拼写。它们不能充当 LAN 父路由、IPv4 网关或删除回执。替换已认领行的同目标邻居会留下 recoveryRequired，模拟删除次数为零。
- 旧邻居脚本把末列当 Netif，实测一组 9 条带 W 标志的物理接口记录仅识别 1 条。合成三条带倒计时、叹号和无到期列的测试，旧版只取到 1 条，新版为 3 条。历史零变化窗口不能单独支持邻居稳定性结论。
- 修复后独立运行 60 秒，59 帧、58 个相邻差分，无读取缺口，每帧 7 条所选接口记录，未见精确邻居模式。该视角缺少目标形态，不能视作 churn 压测通过。

## 离线故障注入

- 原事务、解析展开、计时与内存驱动共执行 14,400 个半秒虚拟 tick。每 tick 插入或移除克隆邻居，120 次到期、108 次 A/B 轮换、12 次解析失败保留原集合。静态与动态共三条保持可核对，累计新增与撤销各 219 次，最终零持有、基线一致。虚拟两小时不代表实际两小时运行。
- 另测三目标切换网关、取消后 DNS 迟到、刷新删除与新增之间切网、模拟睡眠 300 秒后定时器与心跳两种到达顺序。已停止会话没有被重新激活，切换后没有新增。
- 首轮 Flow Debug 在 testWriteFailureFailsAndClosesBothSides 卡住，终止该测试进程。改用仅由 close 解除等待的回调替身，在旧代码的空闲超时测试中可复现等待至测试救援才返回。修复为任务组退出前关闭两端，取消幂等，保留正常 EOF 的反向数据。修复后 TCP 8 项在 Debug / Release 分别重复 20 轮，合计 320 次全部通过，不代表真实 NE 回调已验证。
- 严格 Debug / Release 各通过 ExternalCore 87、ExternalExecution 75、ExternalControl 38、ExternalFlow 40 和独立 RouteAudit 8 项。Python external、external_execution、external_helper、external_flow 共 81 项通过。Release 编译通过 VPNExternalPreview、开启持续试用选项的 VPNExternalHelper、ExternalFlowProvider，未打包或部署。

## 复测方法

在项目根目录以普通用户运行。第一条只运行合成测试，后续为只读采集。输出不含原始网络标识。只读工具成功退出只表示取得过稳定匹配窗口且没有读错或不一致，仍需人工核对 changed、覆盖计数及 topology。

```sh
A=tools/external/RouteAudit
swift test --package-path "$A" -c release -Xswiftc -warnings-as-errors
swift build --package-path "$A" -c release -Xswiftc -warnings-as-errors
BIN="$(swift build --package-path "$A" -c release --show-bin-path)/RouteAudit"
/usr/sbin/netstat -rn -f inet | "$BIN" --summarize-stdin
"$BIN" --compare 100
/usr/sbin/netstat -rn -f inet | "$BIN" --summarize-stdin
python3 -B -m unittest discover -s tests/external -p test_neighbor_churn.py -v
```

替换生产采集器前还需同一签名身份下对照稳定窗口、真实自有行出现与消失、邻居生灭、切网、过期、冲突拒绝及资源上限。任何无法解释的原始差异都阻断替换。
