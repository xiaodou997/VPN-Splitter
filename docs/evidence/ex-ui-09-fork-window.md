# EX-UI-09 · 融合版主窗口、菜单栏和规则测试

2026-12-29 · 基线 `1ce7697` · UX-01/02、RULE-02/06、T-U02/03、T-P01/02 · [设计决定](../adr/ADR-EX-UI-09-fork-window.md)

## 已实现的交互

- 主窗口顶栏切换 VPN 来源。浏览标签保持原会话，正式版点右上角开关才启动或停止。蓝线表示规则要求走 VPN，橙线表示直连。菜单栏显示前五条启用规则和未匹配走法。使用 VPN 应用时，未匹配的连接跟随原 VPN。
- 横拖圆点改走法，纵拖规则预览次序，确认后保存。行末菜单有启停、移动、编辑和测试入口。搜索保留原序号。命中计数只在当前代理能提供时显示。底部版本号可复制。
- 搜索框支持「让 Safari 直连」「example.com 走 VPN」「CN 直连」等限定句式。英文可输入 `Safari direct` 或 `example.com via VPN`。仅预填编辑器，应用仍需核验和明确保存。名称无法唯一匹配时需手动选择。
- ⌘T、菜单栏或行末菜单打开「规则测试」。也可输入「Chrome 访问 api.github.com」或 `Chrome -> api.github.com`，要求清单能唯一识别应用。⌘K 单独查询系统选路，可把结果带入规则测试。试算只用输入、本地地区表和当前方案，不查 DNS、不访问目标、不保存输入。
- 测试按全表原始序号展示匹配项。结果不确定时提示缺少的条件，不允许调整优先级。点「试试优先」只比较副本。只有确认「应用此顺序…」且来源、走法、完整清单和首条命中仍相符时才写回。关闭或还原会放弃预览。已写回的上一步仍可用 ⌥⌘Z 撤销。

## 本次验证

macOS 27.2.1 arm64，Xcode 27.2，Swift 6.4.2。原工作区干净，推送前后用远端提交号确认原始基线。未新增系统权限、持久化项或第三方依赖，未改变 VPN、路由、凭据和签名配置。

| 检查 | 结果 |
| --- | --- |
| `external-test` | Debug 和 Release 各 ExternalPreview 181 项通过、1 项截图按条件跳过，ExternalCore 122 项通过，Python 21 项通过 |
| 规则预览与原生窗口 | 单独运行 RuleInteractionTests、WindowTests、ScreenTests，7 项通过。合成鼠标事件覆盖切换来源、同一个开关启停、横拖只改变一行和打开测试弹窗。检查 780 × 600 和 960 × 650 窗口、菜单栏、添加规则、测试及调整预览的浅深色图 |
| `external-flow-test` 与 `external-execution-test` | 两种配置各 13 + 110、7 + 114 项通过，Python 分别 26、27 项通过 |
| Provider、LocalDev、PolicyCore | 两种配置各 183、212、89 项通过。Provider、LocalDev 的 Python 分别 23、66 项通过 |
| S0 与开发入口 | S0 89 项通过、1 项仅限 Linux，开发入口 17 项通过 |
| `external-build` | 独立预览构建与 ad-hoc 验签通过。预览数据独立，不能开启分流 |
| `external-flow-build --applications --wireguard --openvpn` | Go 1.27.1，三来源 Release 主程序、扩展和后台服务未签名编译链接通过。WireGuardKit 捕获、头文件映射与 App Intents 元数据警告仍在 |

第一轮渲染暴露系统滚动条导致的节点偏移以及测试替身使用了不同的应用清单。现已固定两列坐标，并在截图测试中为两个替身提供同一批合成应用。水平拖动改用全局坐标计算距离，防止随手势移动的圆点抵消位移。

重现截图可指定空目录运行 `VPNSPLITTER_SCREENS=/path/to/output VPNSPLITTER_SCREENS_ONLY=29- swift test --package-path Packages/ExternalCore --filter ScreenTests`。测试应用名称、标识、计数和状态均为样例，不是实际连接记录。

## 未执行

Developer ID 签名、公证、覆盖安装、真实扩展授权、真实 VPN 和公网出口、重连与恢复均为 NOT RUN。没有对正在使用的应用进行替换。现场仍按[原检查清单](rule-order-03-interactions.md#现场验收)核对两种排序下的新连接、未匹配路径和撤销恢复，测试弹窗的预计结果不能代替这些证据。
