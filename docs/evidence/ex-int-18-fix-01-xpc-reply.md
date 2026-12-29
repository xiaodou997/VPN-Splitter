# EX-INT-18-FIX-01 后台服务回复被拒时 App 闪退

2026-12-29 · S4-02 · EX-08、SEC-02、T-E08/10 · 起点 `b9e1c09` · 沿用 [ADR-EX-INT-18](../adr/ADR-EX-INT-18-service-after-update.md)

## 现场证据

macOS 27.2.1 arm64，App 构建号 `20261228.0800`。崩溃报告中主程序的 UUID 与安装版相同。以下均为本机只读检查，未收录原始日志。

- 12 月 29 日 11:52:15，App 连上路由服务后，macOS 因代码签名要求拒绝了回复。同一连接的 XPC 队列随即触发主队列断言。崩溃栈从 Foundation 的错误回调进入 `RouteServiceClient.exchange(_:)`，在 Swift 检查执行队列时以 `EXC_BREAKPOINT` 退出。12 月 24 日另有三次同栈崩溃，未确认当时的 XPC 错误类型。
- 运行中的路由服务启动于 12 月 27 日，早于 28 日更新的 App。上次注册的服务代码摘要与安装包里的不同。磁盘上的 App 和服务都通过了本地严格签名检查。现象符合覆盖更新后仍连到旧服务的情形，系统日志未指明具体哪项签名条件不满足。

## 代码和恢复

`RouteServiceClient` 在主执行器上管理连接。此前错误闭包继承了这个限制，XPC 在自己的队列调用它时，连切回主执行器的代码都执行不到。现在显式标为 `@Sendable`，在回调里区分身份错误与服务不可用，再回到主执行器结束请求、取消超时并关闭连接。

没有更改签名要求、服务权限、注册条件或网络配置。遇到旧服务无法回答时，已有的升级流程可以继续处理错误。此次未触发正式服务的重注册。

## 验证

使用 [匿名 XPC 回归](../../tests/external_execution/test_route_service_xpc.py) 将同一份客户端源码与测试扩展一起编译，只在测试进程内交换合成的 `hello`。第二轮使用不匹配的签名标识，让系统拒绝回复。

- 修改前的优化构建在 LLDB 下复现相同的 XPC 错误回调、Swift 执行器检查与主队列断言。
- 修改后优化构建连续 30 轮通过。正常回复只推进一次序号，签名拒绝返回 `.identity` 并关闭连接，两个分支都没有待完成请求或超时任务。
- 对照安装版和本次未签名 App，崩溃报告里的返回位置紧接安装版错误闭包的 `swift_task_isCurrentExecutor` 调用。新构建里这个闭包已标为 `@Sendable`，没有入口处的执行器检查。

在 Xcode 27.2、Swift 6.4.2 下执行以下检查。Swift 包分别跑 Debug 和 Release，警告按错误处理。

| 检查 | 结果 |
| --- | --- |
| `external-execution-test` | ExternalControl 7 项、ExternalExecution 114 项，Python 27 项通过，含新增的两种优化级别的原生 XPC 测试 |
| `external-test` | ExternalPreview 168 项通过、另 1 项截图按条件跳过，ExternalCore 122 项、Python 19 项通过 |
| `external-flow-test` | ExternalFlowWire 13 项、ExternalFlow 110 项，Python 26 项通过 |
| PolicyCore、S0、开发入口 | PolicyCore 89 项、S0 89 项、开发入口 17 项通过。S0 另有 1 项仅限 Linux |
| `external-flow-build --applications --wireguard --openvpn --fetch` | 未签名编译链接通过。初次离线构建缺少 Go 模块，改用原入口获取锁定依赖，使用本机 Go 1.27.1。原有的 WireGuardKit 捕获、头文件映射和 App Intents 警告仍在 |

签名版覆盖更新、旧服务接替、真实分流和恢复均为 **NOT RUN**。现场验收时应在无活动会话和恢复记录、旧服务仍在的环境中更新签名版，检查首次连接能完成服务切换或明确报告失败，且 App 保持运行。
