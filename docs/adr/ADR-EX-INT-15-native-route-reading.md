# ADR-EX-INT-15 · 产品采集改用内核路由表读取

2026-12-24 · Accepted（待真机验证）· EX-INT-15、S4-04 P3、T-E01/09/12

每次网络采集要启动两次 `netstat` 并解析文字，在 M1 Max 上占去约 24 ms 中的约 17 ms。[EX-INT-13](../evidence/ex-int-13-observation-parity.md) 的原生候选在 100 个窗口与 `netstat` 逐行一致，但没有覆盖本工具自己添加的行、拒绝或黑洞行，也没有在 root 服务中对照。本决策用运行时自检代替事先假设，取代 ADR-EX-INT-13 中“原生读取不作为 App 或服务的依赖”。

1. **逐类核对后才单独使用。** 行的“类别”由标志、下一跳形式、是否主机或默认路由、是否过期组成，不含地址和名称。每个进程第一次见到某类行时，同一窗口按“原生、netstat、netstat、原生”读取，并采用 `netstat` 的结果。四次读取稳定且逐行一致，该类别才可由原生读取单独提供。
2. **定期复核。** 最近一次一致超过 5 分钟后，再完整对照一次。
3. **不一致就停用。** 稳定窗口内只要有一行不同，本进程之后只用 `netstat`，直到重启。原生读取失败或遇到未知字段时，本窗口改用 `netstat`，5 分钟后再试。窗口内表有变化时不下结论。
4. **判定不变。** 每个窗口仍读两次并按 ADR-EX-INT-11 比较，变化仍报 `changedDuringRead`。归属、回执和冲突检查使用的行内容与以前相同。
5. **可见与回退。** 日志只写 `native_route_table=verified|mismatch|unreadable`，不含地址、网卡或计数。回退只需把 `ExternalSystemSnapshotReader` 的默认来源改为 `.netstat`。

解码代码从 `tools/external/RouteAudit` 移入 ExternalCore，开发工具改为引用同一份，避免两份实现。工具的基准始终是 `netstat`。

代价：每类行第一次出现时，该窗口多约 3 ms。
