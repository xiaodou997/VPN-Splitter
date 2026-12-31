# MG-PERF-03 · WireGuard 与 OpenVPN 收发

2026-12-31 · 基线 `b7de0ec` · WG-05、OV-01、DNS-01、REL-02、T-W09/10、T-O01/08、T-D01/02

## 修改范围

只交付 main 源码，公开包仍是 1.4.0。按[桥接决定](../adr/ADR-MG-PERF-03-packet-bridges.md)执行。协议核心、服务器选择、规则顺序、密钥存储、权限和连接恢复流程未变。没有新增线程、进程、系统设置、持久化项或外部依赖。

- [WireGuard](../../tools/wireguard/native/SplitterPacketFlowBackend.swift) 用本次运行的递增序号识别读取回调，拒绝重复或迟到回调。回程只等第一包，按 FIFO 取已就绪的整包，总量不超过一份 MTU，最多 8 包。长度表 16 字节。每包仍单独核对授权、交付并计数，系统拒收不重试。1,420 字节的 MTU 一次只能返回一个 1,420 字节的包。
- [Go 队列](../../tools/wireguard/bridge/packet-flow-queue.go)仍各 32 格。只在有积压时保留已清空的槽位，最多 8 格且不多于积压包数。空槽和有效包共用这 32 格，排空或停止即释放。只在队列从空变为可读，或从满变为可写时唤醒等待者。关闭始终唤醒全部等待者。
- [OpenVPN](../../integrations/openvpn/OpenVPNEngine.swift) 逐包判定一次，全部获准时沿用输入数组。单包借用原始字节及局部长度值，多包一次拼接、一次提交。保留同步调用和停止屏障，核心不跨调用借用指针。
- 两种协议共用的[本地 DNS 判断](../../integrations/wireguard/ManagedNames.swift)先读 IPv4 目的地址。虚拟服务器只处理自己的包，其他包可以跳过解析。配置文件有可用解析器时保留原来的 DNS 检查。

## 同机对照

Apple M1 Max，macOS 27.3.1（26C91），Xcode 27.3，Swift 6.4.4，Go 1.27.1。两版分别优化编译，按旧、新、新、旧交错三组。Swift 每轮预热 1 次，再跑 6 次。每次测整段耗时除以包数或批数。取每轮中位数，再取每版 6 轮中位数。其间存在系统负载波动，未剔除慢轮。各项不能相乘。

| 测量范围 | 包长 | 每批包数 | 旧 → 新 | 倍数 |
| --- | ---: | ---: | ---: | ---: |
| WireGuard 内存回环，每包 | 64 B | 1 | 2,757.00 → 1,910.75 ns | 1.44× |
| WireGuard 内存回环，每包 | 64 B | 32 | 1,370.00 → 1,261.50 ns | 1.09× |
| WireGuard 内存回环，每包 | 512 B | 1 | 3,091.75 → 2,451.50 ns | 1.26× |
| WireGuard 内存回环，每包 | 512 B | 32 | 1,739.75 → 1,649.00 ns | 1.06× |
| WireGuard 内存回环，每包 | 1,420 B | 1 | 3,609.75 → 3,111.00 ns | 1.16× |
| WireGuard 内存回环，每包 | 1,420 B | 32 | 2,223.00 → 2,119.25 ns | 1.05× |
| OpenVPN 输入，每批 | 64 B | 1 | 743.00 → 522.00 ns | 1.42× |
| OpenVPN 输入，每批 | 64 B | 8 | 1,498.50 → 964.75 ns | 1.55× |
| OpenVPN 输入，每批 | 64 B | 32 | 2,950.75 → 1,886.25 ns | 1.56× |
| OpenVPN 输入，每批 | 1,420 B | 1 | 784.50 → 517.75 ns | 1.52× |
| OpenVPN 输入，每批 | 1,420 B | 8 | 1,460.50 → 1,111.50 ns | 1.31× |
| OpenVPN 输入，每批 | 1,420 B | 32 | 3,561.50 → 2,647.75 ns | 1.35× |

WireGuard 每次 32,768 包，从启动到最后一包回写，使用实际 Swift 收发、C ABI、Go 队列及 TUN，框架和协议引擎用内存替身，逐包比较。OpenVPN 每次 65,536 包，从启动到发送完全部输入后再次请求读取，真实 Swift 输入配同步 C 接收替身，检查长度和次序，不含核心等待。两个测试都核对字节总数。两项均未计真实 NE、加解密或线路。大包突发仍受一包一次跨桥及逐包系统写入限制。

### 分配与资源

[Go 基准](../../tests/packet_flow/queue_benchmark_test.go)使用相同驱动，每轮每项以 140 ms 为计时目标，表中为各轮 ns/op 和分配次数的中位数。计时包含校验、复制、加锁、入队及逐包出队，同一个 goroutine 读写，无跨语言调用。

| 1,420 字节包的单队列工作 | 旧 → 新 | 每次分配次数 | 每次累计分配字节 |
| --- | ---: | ---: | ---: |
| 每次写 1 读 1，排空 | 263.45 → 261.30 ns | 1 → 1 | 1,536 → 1,536 |
| 保留 1 包，每次写 1 读 1 | 265.80 → 94.30 ns | 1 → 0 | 1,536 → 0 |
| 保留 8 包，每次写 8 读 8 | 2,116.50 → 745.35 ns | 8 → 0 | 12,288 → 0 |

第一版用 `make` 后再 `copy`，排空场景从 268.15 升至 317.10 ns。发现回退后改为没有可复用槽位时沿用原来的 `append` 复制，重新计时并重跑竞态、桥接和三来源构建。持续积压时固定包长可以复用，首次分配、排空、包长增大仍可能分配。零分配指该基准中单队列的稳态均值。

每包排空时，64 字节包从 42.98 升到 44.67 ns，512 字节包从 111.45 升到 113.50 ns。两者每次仍分配一次。对应的 Swift → Go → Swift 收发整体耗时均下降。

同一批合成进程，用 `/usr/bin/time -l` 测量并取轮间中位数。WireGuard CPU 时间 7.060 → 5.930 秒，峰值 footprint 12.53 → 12.53 MiB，最大 RSS 16.23 → 15.95 MiB。OpenVPN 输入 CPU 时间 0.950 → 0.650 秒，峰值 footprint 2.74 → 2.61 MiB，最大 RSS 4.88 → 4.75 MiB。内存样本有重叠，不能证明真实活动会话资源零增长。

### 其他测量与限制

- 有通配规则且由扩展本地回答 DNS 时，普通 1,420 字节 IPv4 TCP、UDP 包的判定分别从 154.25、155.50 降到 23.00、23.00 ns。配置文件提供解析器时分别为 33.00 → 33.00、33.00 → 33.75 ns。每次 30 万次调用，不含实际查询。
- 另在真实 OpenVPN 核心和本机测试服务器上，只计 `splitter_ovpn_send` 从调用到返回，包含调度和核心处理，不含等待回包。每批 1、8、32 个 1,420 字节包，预热 10 批，测 100 批，每批都确认收到回包。UDP 中位数分别 17.40、59.19、174.35 µs，TCP 分别 22.00、21.21、37.19 µs。单批测量受线程调度影响。这一段的开销明显高于 Swift 组包，未修改协议核心和线程交接。合成输入的倍数不能直接推算为隧道加速。
- 配置文件模式下的流量统计继续按引擎边界计数。系统可能没有接收，真实可用吞吐须从对端核实。目前没有系统性能提升 100 倍的证据。

## 正确性、编译和现场状态

| 验证 | 本次结果 |
| --- | --- |
| packet-flow-test | 14 项通过。包括 Go 竞态检测和 25 个 Swift → C → Go 场景。另以同样替身运行 `go test -race -count=25` 通过 |
| engine-test | Debug、Release 各 WireGuardSupport 29 项、ProviderSession 50 项通过。Python 116 项通过，2 项 Linux 专用检查跳过 |
| provider-runtime-test | ProviderSession 同上，另有 Python 10 项通过。含 31 个宿主场景及合成服务器 DNS 回环 |
| provider-test | Debug、Release 各 ProviderConfiguration 183 项及 Python 23 项通过 |
| openvpn-test | 20 组通过，包括 42 个替身场景、真实核心与本机 TCP/UDP 服务端、IPv6、重连、错误身份与停止。凭据及证书为临时合成数据 |
| external-flow-test | Debug、Release 各 ExternalFlowWire 17 项、ExternalFlow 123 项及 Python 26 项通过 |
| 三来源未签名构建 | `/bin/bash dev.sh external-flow-build --applications --wireguard --openvpn` 编译链接通过。核对了生成工程 65 个源文件、桥接源码与锁、扩展符号、后台服务、主程序与扩展的 arm64 架构。主程序与内嵌扩展均为 1.4.0（20261231.0555）。有上游 WireGuardKit 捕获、旧头文件映射、App Intents 元数据警告及 Xcode 设备/模拟器插件诊断 |
| 真机 | NOT RUN。未安装、激活、改变系统路由或 DNS。WireGuard 真实握手、系统包通道、外部服务器、出口、丢包和长时间资源仍待验 |

新测试覆盖长短包交错、环形队列回绕、短缓冲保留首包、最大 MTU、空槽全部清零及排空释放。旧回调不能认领下一次读取。128 包突发在首包交付后撤销授权，只有第一包送达。OpenVPN 在一批中混入本地 IPv6 拒绝和空包，核对其余 IPv4 内容、顺序和双向字节统计。非对齐切片中指向本地虚拟 DNS 的非 DNS 仍被截留，相邻地址照常通过。

## 复测

从仓库根目录，在有已锁定工具链和依赖缓存的 macOS 上运行。队列基准只复制本项目的 Go 文件到新临时目录，对照版使用完全相同的计时驱动。上述两个包通道的测试分别使用明文回送与本机协议服务器，均不会改动系统网络。

```bash
set -eu
export PATH="$(GOTOOLCHAIN=go1.27.1 GOPROXY=off go env GOROOT)/bin:$PATH"
export GOTOOLCHAIN=local
work=$(mktemp -d)
for rev in b7de0ec HEAD; do
    mkdir "$work/$rev"
    for name in packet-flow-queue.go packet-flow-queue_test.go; do
        git show "$rev:tools/wireguard/bridge/$name" > "$work/$rev/$name"
    done
    cp tests/packet_flow/queue_benchmark_test.go "$work/$rev/"
    (cd "$work/$rev" && GOPROXY=off go test -c -o packet.test ./*.go)
done
for pass in 1 2 3; do
    for rev in b7de0ec HEAD HEAD b7de0ec; do
        echo "$pass $rev"
        "$work/$rev/packet.test" -test.run '^$' -test.bench BenchmarkPacketQueue -test.benchtime 140ms
    done
done
/bin/bash dev.sh packet-flow-test
/bin/bash dev.sh openvpn-engine-build
/bin/bash dev.sh openvpn-test
```

下一步按[测试计划第 10 节](../test-plan.md#10-稳定性与性能基线)，在现场授权、隔离且可恢复的 Mac 上，使用相同服务器、同协议、同 MTU 和相同输入速率逐级加压。记录两端实际收到的包、有效载荷、延迟分位数、丢包、CPU 和内存，比较旧版与新版。每个协议独立做两小时观察、切网、停止与恢复，不混用合成计数和出口证据。
