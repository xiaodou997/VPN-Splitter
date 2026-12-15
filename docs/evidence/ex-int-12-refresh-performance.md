# EX-INT-12 持续会话回归与性能对照

2026-12-16 · macOS 27.2.1 (26B131) · Apple M1 Max arm64 · Xcode 27.2 / Swift 6.4.2

基线 d2bcb2d。本轮实现见 33aa77d、862c894、62945b1、3038eda、58c6a91 和 [ADR-EX-INT-12](../adr/ADR-EX-INT-12-refresh-and-observation.md)。关联 EX-03 / EX-07 / EX-08、RULE-02、REL-02、T-E03 / 06 / 07 / 11 / 12、T-P02 / 03 / 10。

## 控制面

同一份 [benchmark.swift](../../tools/external/benchmark.swift) 分别链接旧版与新版 Release 模块，按旧、新、新、旧运行。每项预热 10 次、正式 100 次，取排序第 95 项。两轮 P95 分别列出。速度比取两轮 P95 均值之比。

| 同机测量 | d2bcb2d | 新版 | 加速比 |
|---|---:|---:|---:|
| 只读快照 | 191.99 / 193.98 ms | 30.78 / 31.45 ms | 6.2× |
| 进程内活动 status | 201.67 / 201.88 ms | 32.73 / 32.06 ms | 6.2× |

status 使用真实 ExternalControlService 和真实只读 capture，模拟认证及租约，无 XPC 往返、并发监控、写入和系统扩展。未改变每次状态查询的同步核验语义。停止、未授权或无关请求不再触发新一轮域名变更。服务端定时器独立负责刷新。原始路由、接口、凭据和真实域名均未写入结果。

对以上两项合并的同一轮 220 次采集，/usr/bin/time -l 的 user + sys 从 6.95 / 7.71 秒降至 5.66 / 5.72 秒，最大常驻内存从 12,599,296 / 12,664,832 字节降至 12,337,152 / 12,484,608 字节。峰值 footprint 分别为 6,537,816 / 6,586,944 和 6,406,744 / 6,554,200 字节，区间有重叠。这是短时进程数据，未证明实际常驻服务每分钟资源零增长。

根因是子进程和管道的等待。保留两次独立 netstat、3 秒截止时间、取消、2 MiB 和 8,192 行限制，改用 poll 就绪和退出通知。未删除逐条写前与写后观察。正常 8 目标的 start 和 stop 仍各需 17 张快照，仅采集部分按新版 P50 估算每阶段约 0.45 秒。真实写入还包括日志、ACK、读回及其他等待。

**未达目标**　快照 P95 通过第一步 50 ms 目标，仍高于 20 ms。活动查询未达到 100 倍。原生 NET_RT_DUMP2 只读结构抽样 56 行，PROTO2、WASCLONED 和拒绝或黑洞行均为零，无法在当前环境验证这些关键字段的等价性。保留原始文本读回语义，未把未经验证的二进制解析器用于授权、删除或 epoch 比较。

## 规则与规划

合成输入，每版五轮的 P95 取中位数。普通编译使用仓库已有种子 20260930，混合 1,000 条 /24。约束规划使用 512 条稀疏 VPN /32、2,048 个 AllowedIPs 前缀和 256 个基础设施约束。Flow 各用 64 个同类规则，未命中，每个样本为 200 次求值的均值，量纲为微秒。

| 离线项目 | d2bcb2d | 新版 | 加速比 |
|---|---:|---:|---:|
| 千条普通编译 | 2.275 ms | 0.659 ms | 3.45× |
| WireGuard 约束规划 | 48.820 ms | 9.592 ms | 5.09× |
| Flow APPLICATION | 0.441 µs | 0.287 µs | 1.54× |
| Flow IP-CIDR | 0.370 µs | 0.220 µs | 1.68× |
| Flow DOMAIN | 0.586 µs | 0.550 µs | 1.07× |
| Flow DOMAIN-SUFFIX | 4.452 µs | 0.981 µs | 4.54× |
| Flow DOMAIN-KEYWORD | 30.030 µs | 1.379 µs | 21.78× |

普通编译在已排序区间里定位和合并受影响的段，保留 first-match。约束规划只在归因变化或基础设施、peer 边界重新判断，维护最多 33 层嵌套前缀。不改协议 AllowedIPs 或路由预算。独立临时差分测试使用种子 20261216、1,000 组输入，旧版与新版动作、归属、路由、遮蔽、基础设施解释、peer 分配的确定性摘要及拒绝诊断一致，835 组接受、165 组拒绝。另有仓库解释器属性测试。

Flow 无规则时仍计数，略过无用的描述符构造。仅含 IP 和应用时跳过主机名规范化。关键词使用有界 ASCII 字节匹配，Unicode 保留原字符串语义。一次尝试直接使用 UTF8View.contains 令 64 条关键词未命中 P95 升至约 194 µs，已舍弃。以上均为新流匹配或规划耗时，不代表中继吞吐、真实出口或第三方兼容性。

## 正确性与回归

- EX-INT-10 / 12。旧版模拟驱动会收到受保护地址的新增请求，旧版 C 适配器在 A→B→A 和累计第九个地址处失败。新测试先复现，修复后通过。实际 C 适配器配合 Darwin I/O 替身验证 1,000 轮、满 8 槽拒绝第九个、旧回执、外部替换和序号耗尽。任何未知写入仍终止并保留恢复路径。
- 事务使用实际持有集合。容量释放后补入被截断答案，已有直连不认领，静态覆盖不误删，归并 /31 的部分地址消失时按 ADR-EX-INT-10 保留整条。解析失败保留当前集合，受保护目标或冲突阻止整批新增并按原规则停止。首次回复保留截断提示。合成管道覆盖延迟分段、EOF、超限、取消和超时。
- 严格 Swift Debug 与 Release 各 780 项通过。AppCore 202、ExternalControl 37、ExternalCore 85、ExternalExecution 71、ExternalFlow 38、ExternalFlowWire 5、ManagedSettings 49、PolicyCore 80、ProviderConfiguration 135、ProviderSession 49、WireGuardSupport 29。
- Python 13 组共 429 项，425 通过、4 项 Linux 专用环境测试跳过。修复 S0 非零退出夹具、临时目录符号链接干扰、弱引用警告、日志替身模块冲突和交付结构变化。未放宽产品权限、锁检查或测试编译警告要求。
- 编译通过。按 Release、warnings-as-errors 同时启用 EXTERNAL_HELPER_ROUTE_TRIAL、EXTERNAL_HELPER_SUSTAINED 构建 VPNExternalHelper 与 VPNExternalPreview 两个 SwiftPM product。未打包、安装、注册或运行。
- NOT RUN。签名安装、真实 DNS 漂移与双出口、睡眠切网中途撤销、争用、长时间资源及吞吐测试仍需按[现场手册](../external-mvp-closure-runbook.md)独立进行。未改网络设置，未触碰本机签名配置。切换旧版前须先安全结束活动会话并审计，不能重放旧回执。

## 复测

在仓库根目录使用本机 Xcode 27.2 的 SwiftPM 输出布局。旧版对照需用同一份测量文件链接旧模块。默认只跑合成输入，最后一行单独选择本机只读观察。命令不会安装、授权或运行 Helper。

```sh
T=$(mktemp -d)
for pkg in ExternalFlow ExternalControl; do
  swift build --package-path "Packages/$pkg" --scratch-path "$T/$pkg" -c release -Xswiftc -warnings-as-errors
done
R="$T/ExternalFlow/release"
C="$T/ExternalControl/release"
swiftc -O -swift-version 6 -warnings-as-errors -parse-as-library -I "$R" -I "$C" \
  tools/external/benchmark.swift "$R"/{PolicyCore,ExternalCore,ExternalFlowWire,ExternalFlowCore}.o \
  "$C/ExternalControl.o" -o "$T/external-benchmark"
swiftc -O -swift-version 6 -warnings-as-errors -parse-as-library \
  Packages/PolicyCore/Sources/PolicyCore/*.swift tools/policy/benchmark.swift -o "$T/policy-benchmark"
"$T/policy-benchmark"
"$T/external-benchmark"
/usr/bin/time -l "$T/external-benchmark" --snapshot
```
