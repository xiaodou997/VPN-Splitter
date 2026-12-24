# EX-RULE-03 · 正式版的网站与 IP 分流

2026-12-24 · S4-04 P3、T-E02/03/06/09 · 决策见 [ADR-EX-RULE-03](../adr/ADR-EX-RULE-03-sites-in-the-service-session.md)

| 项目 | 状态 |
| --- | --- |
| 源码 | 已完成 |
| C 路由层测试（Linux） | 通过，包含两种路由同时持有 |
| 不依赖 Swift 的 Python 测试 | 通过，`umask 077` 下结果相同 |
| Swift 编译与 Swift 测试 | BLOCKED：本次环境没有 Swift 编译器，下载来源被网络策略拒绝 |
| macOS 编译、签名、安装 | NOT RUN |
| 真机功能 | NOT RUN，步骤见 [测试单](../mac-test-sites.md) |

新增的 Swift 代码只经过逐行核对，没有任何编译器检查过。第一次编译可能需要修正。

## 已写好、等待编译后运行的测试

| 场景 | 位置 |
| --- | --- |
| 只开网站、只开应用、一起开、任一先关 | `ExternalLeaseSessionTests`、`RouteSessionTests`、`SiteSplitTests` |
| 网站覆盖应用正在用的地址，再取消覆盖 | `testASiteReplacesTheScopedRowsItCovers` |
| 局域网、DNS、虚拟地址、已有路由、过宽、嵌套、超量的清单被拒且原状不变 | `testARefusedSiteListChangesNothing` |
| 两类名额同时用满（48 + 64） | `testEachKindHasItsOwnRoom`、`testNamesShareTheRoomEvenly` |
| 地址变化、解析失败、旧地址保留 10 分钟 | `ExternalSitesTests`、`testAnswersAreFollowedAndAFailedLookupKeepsThem` |
| DNS 或网关变化、取消、写入被拒、读回缺失、日志失败、回执丢失 | `testAnyOtherFailureUndoesBothKinds` |
| 恢复标记的出现、更新、清除，112 条的大小和旧格式兼容 | `testSitesAloneUseOrdinaryRowsAndTheMarkerFollowsThem`、`testFullSessionMarkerFitsAndRecoveryKeepsTheScope` |
| 路由残留后只能先核查 | `testRowsLeftBehindAreReportedAndAudited`、`testResidueWaitsForAConfirmedCheck` |
| 旧版服务拒绝新消息、消息大小上限 | `RouteServiceTests` |

`RouteSessionTests`、`SiteSplitTests` 和 `ApplicationSplitTests` 只能在 macOS 上运行。

## 只能在 macOS 编译的代码

以下系统接口在改动中用到，只对照公开文档和仓库内已通过编译的同类用法核对过，没有用苹果 SDK 编译：

| 接口 | 用途 |
| --- | --- |
| `getaddrinfo`、`freeaddrinfo` | App 解析域名，代码从旧位置原样移来 |
| `NSXPCConnection`（经 `RouteServiceClient`） | 沿用原连接和签名核对，只增加消息字段 |
| `SMAppService` 状态与注册 | 只开网站时单独申请后台服务授权，沿用原方法 |
| `ProcessInfo.beginActivity` | 会话期间保持网络核查，与应用分流相同 |
| `lstat` | 查看恢复标记是否存在，与原来相同 |
| `ContinuousClock` | 计算 60 秒和 10 分钟，睡眠期间继续计时 |
| SwiftUI `ObservableObject`、`onChange`、`alert`、`sheet` | 新面板和入口，用法与现有界面相同 |
| `RTM_ADD`、`RTM_DELETE`、`RTF_IFSCOPE` | 每条路由各自标明是否限定网卡；常量与原来相同 |
