# EX-PERF-14 · 透明代理的中继名额回收

2027-01-01 · 基线 `39e00a0` · EX-03/07、RULE-06、REL-02、T-E03/09/11/12 · [决定与回退](../adr/ADR-EX-PERF-14-relay-lifetime.md)

## 交付范围

每条已获准的 TCP 或 UDP 流原先在结束时新建一个任务归还名额。在任务调度之前，已经结束的流仍占用名额，可能触发满额拒绝。现在[同一个任务](../../Packages/ExternalFlow/Sources/ExternalFlowCore/ExternalFlowRelayCore.swift)在中继清理结束后完成归还再退出。[引擎](../../Packages/ExternalFlow/Sources/ExternalFlowProvider/ExternalFlowRelayEngine.swift)沿用原准入位置和拒绝动作。TCP 和 UDP 仍共享 512 个名额。没有调高上限、扩展拦截范围、更改首命中规则、调整流量缓冲或增设常驻任务。只交付 main 源码，沿用待发的 1.5.0。

## 名额管理的独立对照

Apple M1 Max，macOS 27.3.1，Xcode 27.3，Swift 6 优化编译，目标 arm64 macOS 26.0。[基准](../../tools/external/relay-benchmark.swift)调用两版实际注册表，旧版按原路径另起归还任务。每轮预热 50 批，正式测 500 批，每批 128 个并发任务，中继内容留空。计时包括启动、准入、退出、查询剩余数及等待全部归还。每批只在归零后开始下一批。旧新新旧交错三组，每版 6 个进程。取各进程内最近秩分位数，再取进程间中位数。

| 每批 128 条 | 旧版 | 本次 |
| --- | ---: | ---: |
| P50 | 105.17 µs | 62.10 µs |
| P95 | 178.46 µs | 81.31 µs |
| P99 | 222.40 µs | 105.65 µs |
| 任务组返回后首次查询，平均待归还名额 | 73.07 | 0 |

另将 511 个名额保持占用，最后一个名额使用完立即再申请，每次等返回 511 后再试。每个进程做 1,000 次。旧版第二次申请有 977～985 次满额拒绝，中位数 981 次。新版六轮均为零。这个合成用例刻意压缩了两次申请的时间间隔，不能用来估算实际用户的拒绝率。已有 512 条活动中继时仍拒绝第 513 条。

名额测试进程还包括上述临界压力测试。`/usr/bin/time -l` 的 user + sys 中位数 0.10 → 0.06 秒，指令数 12.10 → 6.61 亿，峰值 footprint 2.44 → 2.20 MiB。此处没有系统套接字、网络延迟或数据拷贝，P95 下降约 54.4% 只适用于这段调度工作。

第二轮反转先后顺序复核名额测试，P95 从 184.52 降到 74.35 µs。两轮合并，每版 12 个进程，P95 从 179.71 降到 79.73 µs，减少 55.6%。每千次临界申请拒绝中位数 982 → 0。两轮新版均没有遗留名额。

## 内存中的短 TCP 中继

使用实际 ExternalFlowRelay，包括双向拷贝、半关闭、看门狗、关闭和名额归还。两端为内存管道，每条发送一次 512 字节请求和一次 1,024 字节响应。逐条检查两端收到的数据、半关闭、关闭以及中继完成结果。每进程先预热 20 批，再测 200 批，每批 32 条，并等全部归还。第一组每版 6 个进程，再用同一可执行文件交错加测每版 24 个进程。合计每版检查 192,000 条计时中继，未计预热。

| 每批 32 条 | P50 µs | P95 µs | P99 µs |
| --- | ---: | ---: | ---: |
| 第一组 | 234.54 → 231.44 | 313.79 → 326.94 | 360.44 → 387.25 |
| 加测 | 240.83 → 220.83 | 682.56 → 643.46 | 953.46 → 989.02 |
| 合并 | 236.67 → 222.44 | 663.46 → 637.15 | 861.38 → 859.50 |

合并按 30 个进程的各项指标取中位数。进程 CPU 时间 0.115 → 0.100 秒，指令数下降 5.2%，峰值 footprint 7.61 → 7.58 MiB。P50 缩短约 6.0%。第一组 P95 和两组各自的 P99 都有回退，尾延迟收益不稳定。这个测试省略了真实 NE 读写和系统套接字。

## 本机混合建连

只使用 127.0.0.1 和本地 TCP 监听器。每批 8 个 TCP、8 个 UDP 并发申请名额，调用原引擎的 NWConnection 建连函数，等就绪后取消并退出。UDP 只测就绪，没有发送报文。先预热 10 批，再测 200 批。批次计时到任务组返回，最后统一等名额归零。额外等 11 秒将超时回调计入进程资源。每版两组各 4 个进程，第二组反转顺序。

| 组别 | P50 ms | P95 ms | P99 ms | 进程 CPU 秒 |
| --- | ---: | ---: | ---: | ---: |
| 第一组 | 4.945 → 5.001 | 6.317 → 6.516 | 9.451 → 9.042 | 1.41 → 1.43 |
| 第二组 | 9.536 → 15.974 | 18.953 → 37.335 | 31.575 → 55.815 | 1.96 → 2.335 |
| 合并 | 5.211 → 5.202 | 7.829 → 9.170 | 14.092 → 14.499 | 1.42 → 1.45 |

合并后 P95 增加 17.1%，CPU 增加 2.1%，峰值 footprint 32.61 → 32.70 MiB，指令数减少约 0.4%。第二组的前 3 个进程 P95 在 8.53～10.37 ms，后 5 个在 28.20～59.26 ms。负载随时间变化，不能把差异直接归因于归还逻辑。两版最后关闭 100 ms 后都还可看到 3,200 个连接对象，11 秒后均已释放。

补做同进程交替试验，避免把同时段的负载差异全部归给实现。使用本次引擎和注册表，在同一个可执行文件内，每批按旧、新、新、旧循环调用原先的 admit 加独立归还任务或本次 withSlot。每批等名额归零后才测下一批。每进程预热 20 批，再测 200 批，每种方法各 100 批，共 4 个进程。到任务组返回的批次 P95 为 32.977 → 31.801 ms，计至名额归零则为 32.982 → 31.802 ms。按进程 CPU 时钟累加各自 100 批至归零的用时，轮间中位数 1.124 → 1.122 秒。此对照共用同一进程，不能分摊整体峰值内存或空闲时的清理费用。

两种对照方向不同，系统建连是否提速仍未确认。保留名额改动的依据是即时复用的确定性、少一次任务投递、独立注册表和短中继的总体收益。真实扩展若在对等负载下出现稳定的 CPU、峰值或尾延迟回退，停止会话后独立回退这项改动。

## 撤回的拨号计时器

原拨号闭包使就绪后又关闭的连接对象保留到超时回调运行。首轮尝试改用随拨号结束撤销的系统计时器。第二轮保留原计时方式、只清空已完成的引用。两轮的独立 UDP 建连 P95 中位数分别从 157 增至 173 µs、从 199 增至 207 µs。两个对照组的绝对时间不同，只在组内比较。

进一步测试可撤销计时器和一次性取走回调引用的组合。与本次名额优化一起启用，和原基线按旧新新旧交错两组。混合测试中，关闭 100 ms 后仍可由弱引用访问的连接从 3,200 个降至 0，等到 11 秒后两者都是 0。进程峰值 footprint 32.71 → 16.52 MiB，进程 CPU 时间 1.440 → 1.445 秒，指令数增加约 0.42%，批次 P95 从 6.714 增至 6.847 ms。独立 TCP 测试的 P95 从 577 增至 660 µs。没有充分证据支持在原 CPU 和延迟预算内保留这项改动。已撤回拨号改动及专用替身。最终代码仍有这段短时保留。

一次紧接多轮串行测试的混合试跑发生建连失败，当时本机有 16,304 个回环 TCP 连接处于 TIME_WAIT。未采集具体失败码，无法确认唯一原因。整组未完成的混合试跑不计入结果。等待自然回收后，每轮均等待 11 秒并核对存活数。没有调整系统端口或超时配置。

## 复测

从仓库根目录用 zsh 执行。两版都使用本次基准。首轮使用的基准尚未加入 short 模式，原有场景相同。把基准附在临时引擎文件末尾，以调用文件内私有的建连函数，不修改产品可见性。以 `-D BASELINE` 选择旧版名额归还方式。

```sh
set -e
T=$(mktemp -d)
mkdir "$T/base"
git archive 39e00a0 Packages | tar -x -C "$T/base"
for variant in base new; do
  root=$PWD
  flags=()
  if [[ $variant == base ]]; then root=$T/base; flags=(-D BASELINE); fi
  package=$root/Packages/ExternalFlow
  swift test --package-path "$package" -c release -Xswiftc -warnings-as-errors --filter ExternalFlowRelayCoreTests
  R=$package/.build/release
  P=$T/src-$variant
  mkdir "$P"
  cp "$package"/Sources/ExternalFlowProvider/*.swift "$P/"
  cat tools/external/relay-benchmark.swift >> "$P/ExternalFlowRelayEngine.swift"
  swiftc -swift-version 6 -O -warnings-as-errors -package-name externalflow \
    -whole-module-optimization -parse-as-library -target arm64-apple-macos26.0 -I "$R" \
    "$P"/*.swift "$R"/{PolicyCore,ExternalCore,ExternalFlowWire,ExternalFlowCore}.o \
    "${flags[@]}" -o "$T/bench-$variant"
done
for i in 1 2 3; do
  for variant in base new new base; do /usr/bin/time -l "$T/bench-$variant" slots; done
done
for variant in base new new base new base base new; do
  /usr/bin/time -l "$T/bench-$variant" mixed --expiry
done
for scenario in short slots; do
  for i in 1 2 3; do
    for variant in new base base new; do /usr/bin/time -l "$T/bench-$variant" "$scenario"; done
  done
done
for variant in new base base new base new new base; do
  /usr/bin/time -l "$T/bench-$variant" mixed --expiry
done
for i in 1 2 3 4 5 6; do
  for variant in base new new base new base base new; do /usr/bin/time -l "$T/bench-$variant" short; done
done
```

`slots` 和 `short` 不创建套接字。`mixed` 只用本机回环。可选的 `tcp --expiry` 或 `udp --expiry` 各自串行预热 50 次、测量 1,000 次，从调用建连到就绪，不经过名额注册表。不要并行或密集循环建连模式。若本机端口不足，停止采样并等待系统回收后再重跑整组。

## 回归和边界

- **离线**　`external-flow-test` Debug 和 Release 各 127 项代理测试、19 项协议测试，Python 26 项通过。新增测试覆盖满额时跳过中继且不误还别人的名额、128 个任务取消后归零，以及已占 511 个名额时连续 128 次重复使用最后一个名额。原有顺序规则、授权、停止、半关闭和 UDP 边界回归通过。
- **相关模块**　`external-test` 两种配置各 210 项预览和 126 项核心，含 29 号离屏场景，Python 24 项通过。`external-execution-test` 两种配置各 116 项执行和 7 项控制，Python 27 项通过。路由由替身模拟。
- **编译**　`/bin/bash dev.sh external-flow-build --applications --wireguard --openvpn` 未签名编译链接通过。主程序和扩展同为 1.5.0（20270101.0842），连同后台服务均为 arm64，最低系统 26.0。复核 65 个生成工程源文件、WireGuard 引擎补丁与桥接文件、包内服务和两种隧道入口符号。仍有上游 WireGuardKit 捕获、旧头文件映射和 App Intents 元数据警告。
- **签名真机**　NOT RUN。没有安装、激活扩展、改变路由和 DNS 或连接外部 VPN。仍须在获授权的隔离环境复测 macOS 26.x 的真实接管、不同出口、暂停与恢复、切网、断开及长时间 CPU、内存和唤醒。观察计数和本机回环不能代替这些检查。上述结果不证明整机资源零增长或系统提速 100 倍。
