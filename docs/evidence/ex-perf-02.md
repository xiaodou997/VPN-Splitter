# EX-PERF-02 · 突发地址授权与 UDP 转发

2026-12-31 · 基线 `f610470` · EX-03/07、RULE-06/07、REL-02、T-E03/06/09/11/12

## 范围

这次只更新 main 源码，1.4.0 公开包不变。按 [INT-16](../adr/ADR-EX-INT-16-batched-route-transaction.md) 和 [FLOW-13](../adr/ADR-EX-FLOW-13-active-flows.md) 修订执行。没有增加权限、依赖、持久化项目、消息字段、并发或队列上限。

- 地址队列直接取有空位的前缀，一次遍历分发授权与拒绝。预检地址仍单独计数。修复了 60 秒拒绝记录过期后、下一轮清理前到达的连接仍可能被旧记录拒绝的问题。
- [事务](../../Packages/ExternalExecution/Sources/ExternalExecution/ExternalLease.swift)在网站覆盖不变时只排序、展开新地址。网站改变时重新核对作用域。对同一份观察使用刚获得的逐目标判定，写前仍复核最终表。源地址选择直接使用网络字节序，不再把每个目标转回十进制再解析。
- [C 适配器](../../Packages/ExternalExecution/Sources/CExternalRoute/external_route.c)从进程内凭据直接取槽位，再比对仍有效的请求序号。撤销、复用和认领都按同一规则核验。槽位不能独立证明归属。事件缺口、过期观察和不确定写入仍按旧路径停止或恢复。
- [UDP 中继](../../Packages/ExternalFlow/Sources/ExternalFlowCore/ExternalFlowUDPRelayCore.swift)对已存在的对端一次查表完成活动更新和发送判定。普通 IP 使用二进制键。名称、带接口作用域或 IPv4 映射的特殊形式保留原来的系统转换语义。仍按端点及端口独立建连，单流最多 8 个端点。没有额外的端点缓存。

## 结果

Apple M1 Max，macOS 27.3.1（26C91），Xcode 27.3，Swift 6.4.4。新旧版使用相同合成输入和优化编译。按旧、新、新、旧交错执行三组，每版六轮。分别求轮内最近秩 P50、P95，再取轮间中位数。下表每项预热 10 次，正式 100 次。越小越好。

| 计时范围 | P50 旧 → 新 | P95 旧 → 新 |
| --- | ---: | ---: |
| 队列收到 8 个新地址到全部确认 | 4.75 → 4.38 µs | 5.58 → 5.17 µs |
| 同上，24 个地址 | 12.54 → 11.29 µs | 14.27 → 12.21 µs |
| 同上，125 个地址 | 69.54 → 57.44 µs | 78.40 → 63.19 µs |
| IPv4 UDP，向 8 个对端转发 256 包 | 362.40 → 121.40 µs | 409.31 → 136.60 µs |
| IPv6 UDP，同一规模 | 353.65 → 137.37 µs | 397.65 → 154.67 µs |

[基准](../../tools/external/traffic-benchmark.swift)用实际队列及 UDP 中继，合成源和接收端替代系统网络。每包 1,200 字节，复用测试数据。先等八条链路就绪，计时包括端点转换、查表、调度和模拟发送。每个端点必须收到 3,521 包，流必须正常结束。未计真实 NE 读写、网络、回包等待和加解密。扩展队列计时包含检查顺序，不含 IPC、服务处理和系统路由。

| 补充测量 | 旧 → 新 | 限制 |
| --- | ---: | --- |
| 125 个持有项，查验一次 C 回执 | 46.96 → 1.35 ns | 每轮约 200 万次查验的均值，模拟内核 |
| 384 个持有项，同上 | 133.03 → 1.35 ns | 仅查找和验证，不能推算整批或全机加速 |
| 125 个新地址，每批 8 个，内存日志 | 4.09 → 3.14 ms | 实际 Swift 事务，模拟路由和选路 |
| 同批次，临时目录真实日志 | 24.80 → 23.81 ms | 同步写入保留，只有约 4% 的中位耗时下降 |
| 191 个新地址，每批 8 个，临时目录真实日志 | 44.02 → 39.96 ms | 实际上限另有 1 个预检地址 |

事务每轮预热 3 次，测量 10 次，表中为六轮中位数的中位数。使用 ExternalLeaseTests 的 Driver 和临时文件日志测试入口。预先持有预检地址，按批新增连续公网地址，逐批调用 confirmPaths，最后要求停止后只剩原表。文件组包含实际同步，未操作正式恢复标记。C 回执计时另用原生路由测试替身，Swift 事务驱动不包含此项。不能将各项收益相乘。

## 正确性与资源

- 额外用固定种子 20261231 做 1,500 轮应用、网站与受保护地址混合增删。每轮对照完整集合，逐轮比较两版持有数、拒绝数、增删、日志、快照及选路调用计数，全部一致。停止后两版均为 5,785 次模拟新增和等量撤销，原表恢复。
- 125 个新地址在新鲜观察条件下仍有 32 次表观察、2,202 次选路核对、375 次新增事件记录。最初夹具的观察已过去 1 秒，实际有 48 次观察。已分别测试 250 ms 以内复用和超时重新读取。C 替身覆盖槽位越界、错误序号、撤销、复用、通知和故障清理。
- 保留 1,024 个合成 IP 的往返测试和特殊端点对照。在初版对照中发现，系统把某些 IPv4 映射文本还原为 IPv4，直接按 IPv6 重建会改变地址族。已保留它们原来的转换并复测。去掉普通名称和带作用域地址的冗余解析后，名称、带作用域和映射形式的单次键构造与比较 P50 分别为 0.50 → 0.20、1.17 → 0.91、1.00 → 0.69 µs，每个样本含 256 次。
- arm64 上端点和报文结构的 stride 仍分别为 24 和 40 字节。直接把系统端点嵌入报文会达到 80 字节，未采用。队列与 UDP 合成进程的 user + sys 中位数 0.09 → 0.04 秒，峰值 footprint 中位数约 2.54 → 2.52 MiB。两组范围重叠，单轮最高值新版高约 32 KiB。尚不能证明活动会话资源零增长。

## 回归和复测

| 验证 | 本次结果 |
| --- | --- |
| external-test | Debug、Release 各 ExternalPreview 203、ExternalCore 126 项通过。含 29 号离屏场景。Python 24 项通过 |
| external-flow-test | 两种配置各 ExternalFlow 123、ExternalFlowWire 17 项通过。Python 26 项通过 |
| external-execution-test | 两种配置各 ExternalExecution 116、ExternalControl 7 项通过。Python 27 项通过，内核由替身模拟 |
| 三来源未签名构建 | Go 1.27.1。原入口 `external-flow-build --applications --wireguard --openvpn` 编译链接通过。主程序与内嵌扩展同为 1.4.0（20261231.0441），后台服务在包内。仍有上游 WireGuardKit 捕获、旧头文件映射和 App Intents 元数据警告 |

从仓库根目录使用 zsh。对照旧模块时也使用本次的 traffic-benchmark.swift。

```sh
/bin/bash dev.sh external-flow-test
R=Packages/ExternalFlow/.build/release
T=$(mktemp -d)
swiftc -swift-version 6 -O -warnings-as-errors -package-name externalflow \
  -whole-module-optimization -parse-as-library -target arm64-apple-macos26.0 -I "$R" \
  Packages/ExternalFlow/Sources/ExternalFlowProvider/*.swift tools/external/traffic-benchmark.swift \
  "$R"/{PolicyCore,ExternalCore,ExternalFlowWire,ExternalFlowCore}.o -o "$T/traffic"
/usr/bin/time -l "$T/traffic"
```

未签名发行、安装、激活扩展或改变系统网络。真实浏览器首条与末条授权、QUIC 吞吐、双出口、丢包、切网、恢复和至少两小时资源对照均为 NOT RUN。按[实机测试](../mac-test-stage-2.md)在经授权的隔离环境验收，S0–S5 门槛不变。如出现端点或归属差异，先停止会话、核查自有记录，再独立回退对应改动，不重放旧凭据。
