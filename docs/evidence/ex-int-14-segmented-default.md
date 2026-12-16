# EX-INT-14 分段默认路由与持续试用版

2026-12-16 · [识别条件](../adr/ADR-EX-INT-14-segmented-default.md) · EX-01～08、T-E01～06、T-E09、T-E11、T-U01。此次目标是让符合现场形态的 IPv4 目标进入受限试用预检。实际出口和终止后的系统状态待本轮用户验收。

## 自测一条规则

只在允许测试、有独立恢复方式的本机环境操作。不要用远程控制所依赖的连接做实验。新版本只需要同一份控制 App 和其中的 Helper。

1. 将已签名的 `VPN-Splitter-ExternalControl.app` 整体复制到“应用程序”，从那里打开。进入应用设置，点“检查状态”。首次使用点“申请系统授权”，按 macOS 提示批准后点“测试 Helper 通信（只读）”。遇到恢复提示先在恢复页核查。
2. 连接原 VPN，点“检测当前网络”。现场样本预期为“分段默认路由（IPv4）”。另选两个有权限的 IPv4 测试目标，确认两者的新连接原本均走 VPN，且能用出口地址区分物理网络与 VPN。保留第二个作为对照。
3. 在规则页新建独立方案，仅添加第一个目标的 IPv4 地址并保存。在分流会话页点“用已保存方案进行预检”。核对目的地址、网关、接口和 `wouldAdd`。若已有直连、未识别、出现冲突或权限不符，停止测试。不要改默认路由、DNS 或第三方保护策略。
4. 核对后勾选确认，点“开始 IP 分流（试用）”。确认窗口最长 15 秒，过期后重新预检。保持 App 运行，用两个目标分别新建 IPv4 连接。预期第一个目标走物理网络，对照仍走 VPN。只看到路由读回，不能确认实际出口。
5. 点“停止 / 撤销”，确认剩余回执为 0。在恢复页点“核查恢复状态（只读）”，预期 `noRecovery`。再次新建连接，确认两者均已回到原出口。遇到残留、失联或 `recoveryRequired`，保留现场，不要重复应用、强删路由或手删恢复记录。

第一轮只需记录通过到第几步、界面错误码、两条出口是否符合预期、回执数和恢复状态。不分享原始地址、路由表、配置或签名材料。暂缓睡眠、切网和两小时实测。

## 本机只读实测

Apple Silicon arm64，macOS 27.2.1（26B131）。基线 0604621 的 RouteAudit 对照 10 个窗口全部 `unsupportedTopology`。现场为唯一物理 /0 与单隧道的上半区 /1，26 个同下一跳的分段网络，空缺为 0/8 和一段有独立直连证据的私网 /24。只记录结构，不推断厂商、加密或出口。

| 项目 | 结果 | 实际边界 |
| --- | --- | --- |
| Release RouteAudit | 100/100 稳定窗口均识别，两种读取结果及 epoch 差异均为 0。完整采集 P50 26.46 ms、P95 30.78 ms | 普通用户进程，未覆盖自有或黑洞行。生产仍双读 netstat |
| Release 前台工具 probe | 20 轮 × 3 个 IPv4，60/60 次均通过目标和网关 GET，写入尝试均为 0 | 只查询内核，未向目标发送流量 |
| 实际 ExternalHelperLease.prepare | 以本地临时普通进程调用本版预检代码，30/30 次均返回分段标记及 3 个 wouldAdd。虚拟地址、回环各拒绝一次，/23 超限拒绝一次 | 没有调用 start、真实域名解析、root 服务或 XPC。不能外推到签名 Helper 的可见路由表 |
| 持续控制版 | 本机 Developer ID App 和 Helper 均为 arm64 Release，安全时间戳、runtime、双标识、同团队、严格验签、SHA-256 和 v2 服务元数据核对通过 | 未公证、安装、注册、启动或请求管理员权限 |

## 离线与构建

- Swift 6，warnings-as-errors，Debug 和 Release 各 257 项通过。ExternalCore 93、ExternalExecution 77、ExternalControl 39、ExternalFlow 40、RouteAudit 8。
- Python 离线合同共 81 项通过。external 27、external_execution 26、external_helper 15、external_flow 13。编译替身和路由事件替身不计入真实授权或写入。
- 合成分段测试逐条删除 26 个网段，覆盖不完整、同键竞争、缺口错配、多缺口、公网缺口、作用域、拒绝标志、保护地址和域名复核。模拟事务验证静态网段与域名刷新共存、启动前或活动中缺段的拒绝和自有撤销。Flow 守卫未对新形态开放自动恢复。
- [控制版构建](../external-helper.md#持续-ip-分流试用构建)使用原入口。启用 route-trial 后 App 和 Helper 同时采用 Release，默认无写权限的开发构建仍用 Debug。Flow Probe App 和扩展另行使用 Xcode 无签名编译链接，不涉及扩展安装或批准。该独立实验工程仍有资源目录、旧式头文件映射和 AppIntents 元数据警告，持续试用控制版构建日志无警告。

## 复核

在项目根目录执行以下只读命令。probe 仅查询系统路由，终端会显示本机网络字段，分享结果时仅保留计数和错误类别。

```sh
scratch=$(mktemp -d)
swift run --package-path tools/external/RouteAudit --scratch-path "$scratch/audit" -c release RouteAudit --compare 100
swift build --package-path Packages/ExternalExecution --scratch-path "$scratch/lease" -c release --product VPNExternalLease
"$scratch/lease/release/VPNExternalLease" probe 198.51.100.4 203.0.113.7 64.0.0.1
```

本批实际双出口、真实 ADD/DELETE、退出残留、真实 DNS 轮换、睡眠切网、两小时资源、吞吐和发行均为 NOT RUN。历史样本不代替本构建验收。发现问题先结束试用、核查恢复状态，后续用新提交撤回新增识别，保留用户方案和审计记录。
