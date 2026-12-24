# Mac 测试单：转发修正与提速

2026-12-24 · 分支 `claude/stage-2-speedup`，尚未合入 main。全部改动只在 Linux 上测过，没有在真机上运行。本单供在 Mac 上执行测试的人或 AI 使用。

已回报的结果：`external-test` 在 macOS 27.2.1、Xcode 27.2 上通过；`external-execution-test` 有 1 项失败，在 umask 077 下可以复现同一处错误，已修正，待重跑。

## 测什么

| 提交主题 | 内容 | 状态 |
| --- | --- | --- |
| EX-FLOW-12 | 5 处中断：UDP 关闭后空转、地址用满结束会话、TCP 未连通就报成功、安静连接 75 秒被关、慢端点拖住其他端点 | 已在 main |
| EX-FLOW-13 | 2 处中断：下载途中被误停、一个 UDP 套接字联系第 9 个对端时整条失败 | 已在 main |
| EX-INT-15 | 原生读取路由表，与 `netstat` 对照，不一致自动退回 | 仅本分支 |
| EX-INT-16 | 一批路由共用一次前后核对，失败撤销整批 | 仅本分支 |
| EX-FLOW-14 | 新连接需要地址时立即通知 | 仅本分支 |
| EX-INT-17 | 网络有变化才重新采集，15 秒兜底 | 仅本分支 |
| EX-FLOW-15 | 连续失败时先检查直连，不通才停止 | 仅本分支 |

## 规则

- 在用户已有的仓库目录工作。有未提交的改动时先停下，问用户怎么处理，不要覆盖、暂存或丢弃。
- 不合并、不推送 main，不改写历史，不删除分支。
- 第 1 步不改网络，可以直接做。第 2 步起会替换已安装的应用，第 3 步会增删临时路由，都要用户在场并先同意。
- 只通过应用里的「开启应用分流」和关闭按钮改变路由。不手工增删路由，不清空路由表，不改 DNS，不操作原 VPN（需要断开时请用户来做）。
- 不关闭 SIP、Gatekeeper 或任何系统策略。网络扩展、后台服务的授权和密码由用户自己处理。
- 记录和回报里不写真实 IP、域名、账号、证书名称或 Team ID。

## 1. 编译和离线测试

```bash
git fetch origin
git switch claude/stage-2-speedup && git pull --ff-only
/bin/bash dev.sh external-test
/bin/bash dev.sh external-execution-test
/bin/bash dev.sh external-flow-test
/bin/bash dev.sh external-helper-test
/bin/bash dev.sh external-flow-build --applications
```

通过标准：全部成功，警告按错误处理。

后五条命令互不依赖。某一条失败时，保存它的第一处错误原文，继续跑其余几条，一次带回全部失败；只要有一条没通过，就不进入第 2 步。同时记录 `umask` 的输出。

下列文件第一次用苹果 SDK 编译，出错时先看这里：

- `Packages/ExternalCore/Sources/ExternalCore/`：`ExternalNativeRouteTable.swift`、`ExternalSystemSnapshot.swift`、`ExternalNetworkChanges.swift`
- `Packages/ExternalCore/Sources/ExternalPreview/`：`ApplicationSplit.swift`、`ApplicationSplitPanel.swift`、`ApplicationReviewPanel.swift`
- `integrations/external-flow/NativeApplicationProxy.swift`
- `Packages/ExternalExecution/Sources/RouteService/RouteServiceMain.swift`
- `Packages/ExternalFlow/Sources/ExternalFlowProvider/` 的三个文件

编译错误可以在本分支上做最小修正，另起一个提交，不改变行为，不删改、不跳过测试；推送前问用户。测试失败时不要改测试。

## 2. 签名和安装（用户在场）

1. 先在已安装的旧版上量基线：开启分流、不使用所选应用，记录 5 分钟内三个进程（VPN Splitter、VPNRouteService、FlowProbeExtension）各自增加的 CPU 时间，除以 300 秒。再用浏览器开发者工具，记录 10 个首次访问站点的“Initial connection”耗时中位数。然后关闭分流。
2. 按 `docs/external-development.md` 使用用户现有的签名参数构建，按原流程公证。备份 `/Applications/VPN Splitter.app`，再整体替换。
3. 用户在系统设置中批准扩展和后台服务。

## 3. 真机验证（用户在场，原 VPN 在线，敏感工作已暂停）

| 编号 | 操作 | 通过标准 |
| --- | --- | --- |
| A | 开启分流，访问一个显示出口 IP 的站点，与未选应用对照 | 所选应用为直连出口，其他应用仍走原 VPN |
| B | 不使用所选应用 5 分钟，按基线方法量 CPU | 三个进程合计低于单核 1%，并低于基线 |
| C | 10 个首次访问站点的“Initial connection”中位数 | 比基线少 80 ms 以上 |
| D | `log show --last 1h --predicate 'subsystem == "io.github.xiaodou997.VPNSplitter" AND category == "routes"'` | 出现 `verified`，没有 `mismatch`、`unreadable` |
| E | 下载 1 分钟以上的大文件，同时打开 5 个以上直连打不开的站点 | 下载不断，分流保持开启 |
| F | 静置 1 分钟后，连续打开 5 个以上直连打不开的站点 | 分流保持开启，能直连的站点仍可打开 |
| G | 网页视频通话 5 分钟，再访问一个使用 QUIC 的站点并关掉标签页 | 通话正常；关掉后扩展的 CPU 回到接近 0 |
| H | 保持一条安静的 WebSocket、SSE 或 SSH 连接 3 分钟以上 | 连接仍可用 |
| I | 所选应用连接一个没有监听的公网端口 | 立即报连接失败 |
| J | 短时间打开大量站点，使临时地址接近 48 个，再关掉这些页面 | 会话不停止，已有连接不断，之后新站点可用 |
| K | 关闭分流 | 2 秒内恢复原 VPN；`netstat -rn -f inet` 中没有同时带 `2` 和 `I` 标志的主机行；`/private/var/run/io.github.xiaodou997.VPNSplitter.InterfaceTrial/active` 不存在 |
| L | 再次开启，由用户断开原 VPN；恢复后再开启，由用户切换 Wi-Fi | 两次都在 3 秒内自动停止，K 的检查全部通过 |
| M | 再次开启，合盖睡眠 1 分钟后唤醒 | 分流已停止，K 的检查全部通过 |
| N | 正常使用 30 分钟 | 没有意外停止；记录 CPU 与内存 |

## 4. 失败时

1. 先在应用里关闭分流，再做 K 的检查。
2. 仍有残留或显示“上次关闭待核对”时，用应用的「帮助与恢复」。不删除标记和锁文件，不清空路由表，不强制结束进程；处理不了就停下，告诉用户。
3. 要回到旧版时，确认 K 通过后，用备份整体替换应用。
4. 每项是单独的提交，后一项依赖前一项。需要定位时，从 main（`ac8a68c`）起按顺序逐个提交构建，不要单独抽掉中间一项。
5. D 出现 `mismatch` 时应用会自动改用 `netstat`，仍可继续测试，但要回报。

## 5. 回报格式

```text
分支与提交：
Mac 型号 / macOS / Xcode 版本 / umask：
第 1 步：每条命令 通过或失败；每条失败的都附第一处错误原文（文件、行号、信息）
为编译做的修正：文件和原因，没有写“无”
第 2 步：签名、公证、安装 通过、失败或未做
基线：CPU __%，首次连接中位数 __ ms
A–N：每项 通过、失败或未做；B、C、N 写数值；失败项写操作步骤和看到的提示
结束状态：分流已关闭 是/否，临时路由 __ 条，恢复标记 有/无，原 VPN 正常 是/否
```
