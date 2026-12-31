# EX-PERF-01 · 地址、规则行和网页回执

2026-12-31 · 基线 `c7cc133` · EX-03/07、RULE-02/06、DNS-04、UX-02、T-E03/09/11、T-D06/09、T-P01/02、T-U02/03

## 交付范围

只交付 main 源码。无权限、依赖、持久化、消息格式或并发上限变更。1.4.0 公开安装包未变。以下计时限于本机离线实验，未验证真实 VPN 吞吐提升或资源零增长。

| 路径 | 变化 | 保持的边界 |
| --- | --- | --- |
| [地址与批量审核](../../Packages/ExternalCore/Sources/ExternalCore/ExternalPreview.swift) | 固定地址范围使用解析好的 CIDR，每次观察只组装一次动态保护集合 | 保留、fake-IP 和普通非公网目标分别处理。逐项返回原始顺序的结果，不跨观察复用权限 |
| [连接释放](../../Packages/ExternalFlow/Sources/ExternalFlowProvider/ExternalFlowRelayEngine.swift) | TCP 连接与每个 UDP 对端按申请时的地址释放，含失败路径 | 共享地址要等最后一个持有者离开。地址不明保留全查，授权和撤销流程不变 |
| [覆盖提示](../../Packages/ExternalCore/Sources/ExternalPreview/SplitListModel.swift) | 只缓存当前清单已查部分的行号，初次至少算 16 行或到表尾。向下滚动时按需扩展 | 编辑、重排、撤销、重载和保存回滚时失效。方案 ID 区分复用行 ID 的副本。仍按原表顺序、启用状态与应用范围计算，不缓存实际分流结果 |
| [网页确认](../adr/ADR-EX-FLOW-20-ordered-web.md) | 有等待者时取消新版本回执的第二次挂起，按版本结束等待，替代每 10 ms 的轮询 | 单条在途消息。收到回执立即恢复普通等待，连续两次普通等待之间最多一次提前回执。超时沿原 DNS 回答，候选表不授权直连 |

## 同机对照

Apple M1 Max，arm64，macOS 27.3.1（26C91）。本机 Xcode 更新使一次复编失去 27.2 SDK。下列两版重新用相同的 Xcode 27.3、SDK 27.3、Swift 6.4.4 编译。Swift 模块使用 `-O -whole-module-optimization`，界面模型使用 SwiftPM Release。每项按旧、新、新、旧跑两组，每版四轮，分别取轮内 P50、P95 后再取轮间中位数。一般预热 10 个样本，测量 100 个，分位点使用最近秩。批均值不能表示一次网络请求的尾延迟。

| 合成场景 | 旧 P50 → 新 P50 | 旧 P95 → 新 P95 |
| --- | ---: | ---: |
| 公网 IPv4，512 次判定的单次均值 | 4.238 → 0.0305 µs | 4.431 → 0.0325 µs |
| 256 个 IPv4 网页候选，续租请求 | 1.951 → 0.840 ms | 2.068 → 0.909 ms |
| 两条有序规则、无名称的 IPv4 选路，100 次均值 | 4.915 → 0.594 µs | 5.208 → 0.636 µs |
| 队列持有 125 个地址，加入再释放，32 次均值 | 16.99 → 0.688 µs | 17.87 → 0.714 µs |
| 256 条 IPv4 规则，前 12 行状态 | 0.409 → 0.188 ms | 0.434 → 0.197 ms |
| 同上，末 12 行状态 | 6.302 → 0.234 ms | 6.473 → 0.246 ms |
| 主动计算全表状态，测量 25 次 | 71.78 → 4.58 ms | 72.71 → 4.69 ms |

- 新版的[合成基准](../../tools/external/benchmark.swift)分别链接两版模块。公网判定遍历 8,192 个分散输入，校验命中总数。续租含编码、解码、租约和公网检查，不含 IPC、选路探测或回复。只读 `--snapshot` 仍可单独运行。旧工具引用已删除的控制服务，现移除失效的 status 样本，不用替身宣称现有服务已测。
- 独立临时驱动使用真实 OrderedRelay 和 ApplicationRouteQueue，比较同一队列的全查和已知地址入口。地址已持有，加入者使用新 UUID，计时未含系统对象或路由写入。另以 House 夹具连接实际 SplitProduct，交替两种走法，使用互不覆盖的 /32。分流关闭，测量状态计算，未计 SwiftUI 绘制。试过首次计算整张表，发现首屏变慢，改为按需计算。最终直接计时首次取前 12 行，四轮中位数 0.432 → 0.220 ms。
- 另用 OrderedWebTests 的 DNS 替身和 ApplicationSplit 循环，按请求的 hold 等待。旧、新、新、旧各一轮，每轮 12 个通配符查询，到达相位从 10 到 230 ms，步长 20 ms。等待 P50 的轮间中位数 375 → 133 ms。每轮扩展消息调用旧版 26、25 次，新版 26、26 次，统计截止时可能已有下一条在途。未验证实际消息频率和浏览器首字节时间。
- 额外差分比较 32,852 个地址的三类结果，以及固定种子 20261231 的 1,000 份混合清单，129,885 行中 69,711 行被覆盖。是否覆盖、第一条覆盖的原序号和地址类别逐项一致。保留了范围边界、DNS 变更、混合条件、共享持有者、候选版本和取消等单测。新增回执测试在旧代码上观察到连续两次 250 ms 挂起，修改后通过。

## 资源与待验

`/usr/bin/time -l` 记录短时测试进程。界面驱动 user + sys 中位数 4.245 → 0.500 秒，峰值 footprint 中位数增加约 56 KiB。DNS 驱动 CPU 0.12 → 0.08 秒，峰值中位数增加约 24 KiB。两项的峰值样本区间均重叠。代理测试驱动峰值中位数下降约 40 KiB。样本不足以判断常驻内存变化。行号缓存最多 256 项，每个等待回答最多一个可取消的计时任务，受现有 128 个问题上限约束。

下一步在已授权的隔离网络按[活动会话测试](../mac-test-stage-2.md)和[网站测试](../mac-test-sites.md)做相同出口与工作量对照。记录三进程 CPU、峰值和稳定内存、唤醒、控制消息数、描述符、DNS 等待、紧接着的地址授权 P95、拒绝、双出口、停止和恢复。静置五分钟、持续两小时并覆盖睡眠切网。若资源增加或出现错误出口，停止推广并单独回退对应改动。未改队列容量、路由批次、落盘同步、WireGuard 或 OpenVPN 包通道。

## 复测

从仓库根目录使用 zsh。以下命令默认仅用合成输入。在旧版源码上复测时也须用本次的 benchmark.swift。

```sh
/bin/bash dev.sh external-flow-test
R=Packages/ExternalFlow/.build/release
T=$(mktemp -d)
swiftc -O -swift-version 6 -warnings-as-errors -parse-as-library -target arm64-apple-macos26.0 \
  -I "$R" tools/external/benchmark.swift "$R"/{PolicyCore,ExternalCore,ExternalFlowWire,ExternalFlowCore}.o \
  -o "$T/external-benchmark"
"$T/external-benchmark"
VPNSPLITTER_SCREENS="$T/screens" VPNSPLITTER_SCREENS_ONLY=29- /bin/bash dev.sh external-test
/bin/bash dev.sh external-execution-test
```

| 本轮验证 | 结果 |
| --- | --- |
| external-test | Debug、Release 各 ExternalPreview 203、ExternalCore 125 项通过，含编号 29 的离屏场景，浅色与深色共 14 张。Python 24 项通过 |
| external-flow-test | 两种配置各 ExternalFlow 119、ExternalFlowWire 17 项通过。Python 26 项通过 |
| external-execution-test | 两种配置各 ExternalExecution 114、ExternalControl 7 项通过。Python 27 项通过，内核操作用替身 |
| 三来源 Release | 固定依赖首次缺缓存，按原入口获取。Go 1.27.1，`external-flow-build --applications --wireguard --openvpn` 编译链接通过，主程序与内嵌扩展均为 1.4.0（20261231.0354），后台服务在包内。仍有上游 WireGuardKit 捕获、旧头文件映射和 App Intents 元数据警告 |
| 签名、发行、真机 | NOT RUN。未打包发布、安装、激活扩展或改变系统网络。S0–S5 状态不变 |
