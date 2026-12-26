# Mac 测试单：按应用分流

2026-12-24 · 转发修正与提速已合入 main。本单供在 Mac 上测试的人或 AI 使用。先保证功能能用；性能和长期稳定性由用户在日常使用中反馈，不作为必测项。

2026-12-26 在 20261226.0839 上必测项全部通过，见 [真机测试](evidence/real-test-2026-12-26.md)。可选项里 J 通过，B 没有达到目标，其余未做。

## 规则

- 会替换应用或开启分流的步骤要用户在场并先同意。只用应用里的开启和关闭按钮，不手工改路由或 DNS，不关闭系统保护。断开 VPN、切换网络、系统授权和重启由用户来做。
- 有未提交的改动时先停下问用户。不推送 main，不改写历史，不删除分支。
- 回报里不写真实 IP、域名、账号、证书名称或 Team ID。

## 必测：功能能用

原 VPN 在线，只选一个应用（例如 Chrome）。第一次开启时 macOS 会问“想添加代理配置”，由用户点「允许」，可以慢慢看，不影响开启。

| 编号 | 操作 | 通过标准 |
| --- | --- | --- |
| 1 | 设置页点「检查连接」，再查看主程序、`FlowProbeExtension`、`VPNRouteService` 三个进程的程序路径和文件 | 三个都来自当前安装的版本，`VPNRouteService` 位于 `/Applications/VPN Splitter.app` 内 |
| 2 | 开启分流，所选应用和未选应用各打开一个显示出口 IP 的站点 | 所选应用为直连出口，未选应用仍走原 VPN |
| 3 | 用所选应用正常浏览 5 分钟 | 分流没有自动停止 |
| 4 | 关闭分流 | 所选应用恢复原 VPN 出口；`netstat -rn -f inet` 中没有同时带 `2` 和 `I` 标志的主机行；`/private/var/run/io.github.xiaodou997.VPNSplitter.InterfaceTrial/active` 不存在 |
| 5 | 再开启一次，重复 2 和 4 | 结果相同，macOS 不再询问代理配置 |

第 1 项不通过时不要继续，先回报。

## 失败时

1. 先在应用里关闭分流，再做第 4 项的检查。
2. 仍有残留或显示“上次关闭待核对”时，用应用的「帮助与恢复」。不删除标记和锁文件，不清空路由表，不强制结束进程；处理不了就停下，告诉用户。
3. 保存界面提示的原文，以及
   `log show --last 10m --predicate 'subsystem == "io.github.xiaodou997.VPNSplitter"'` 的输出。日志只含固定的状态词和计数，不含地址。会话由服务停止时看 `session_ended`，由应用停止时看 `applications_ended`，这一行写明原因。
4. 要回到旧版时，确认第 4 项通过后，用备份整体替换应用。

## 回报格式

```text
提交：
macOS 版本：
1–5：每项 通过、失败或未做；失败项写操作步骤和提示原文
结束状态：分流已关闭 是/否，临时路由 __ 条，恢复标记 有/无，原 VPN 正常 是/否
```

## 可选：离线测试、性能和特殊场景

不影响日常使用时可以不做。离线测试不改网络：

```bash
/bin/bash dev.sh external-test
/bin/bash dev.sh external-execution-test
/bin/bash dev.sh external-flow-test
/bin/bash dev.sh external-helper-test
/bin/bash dev.sh external-flow-build --applications
```

CPU 按 5 分钟内三个进程增加的 CPU 时间除以 300 秒计算。“恢复检查”指必测第 4 项。

| 编号 | 操作 | 期望 |
| --- | --- | --- |
| B | 不使用所选应用 5 分钟，按基线方法量 CPU | 三个进程合计低于单核 1%，并低于基线 |
| C | 10 个首次访问站点的“Initial connection”中位数 | 比基线少 80 ms 以上 |
| D | `log show --last 1h --predicate 'subsystem == "io.github.xiaodou997.VPNSplitter" AND category == "routes"'` | 出现 `verified`，没有 `mismatch`、`unreadable` |
| E | 下载 1 分钟以上的大文件，同时打开 5 个以上直连打不开的站点 | 下载不断，分流保持开启 |
| F | 静置 1 分钟后，连续打开 5 个以上直连打不开的站点 | 分流保持开启，能直连的站点仍可打开 |
| G | 网页视频通话 5 分钟，再访问一个使用 QUIC 的站点并关掉标签页 | 通话正常；关掉后扩展的 CPU 回到接近 0 |
| H | 保持一条安静的 WebSocket、SSE 或 SSH 连接 3 分钟以上 | 连接仍可用 |
| I | 所选应用连接一个没有监听的公网端口 | 立即报连接失败 |
| J | 短时间打开大量站点，使临时地址超过 48 个（上限 192），再关掉这些页面 | 会话不停止，已有连接不断，之后新站点可用 |
| L | 再次开启，由用户断开原 VPN；恢复后再开启，由用户切换 Wi-Fi | 两次都在 3 秒内自动停止，恢复检查全部通过 |
| M | 再次开启，合盖睡眠 1 分钟后唤醒 | 分流已停止，恢复检查全部通过 |
| N | 正常使用 30 分钟 | 没有意外停止；记录 CPU 与内存 |
