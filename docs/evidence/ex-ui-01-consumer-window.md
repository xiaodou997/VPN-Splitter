# EX-UI-01 分流窗口与规则交换

2026-12-17 · S4-04、EX-01～08、T-U02～05、T-E01～06、T-E11 · [设计决策](../adr/ADR-EX-UI-01-consumer-window.md)

## 给试用者

构建号 4 起，WireGuard 目标与停用的应用规则可在主窗口分别保存。请先看[新版操作步骤](s4-04-unified-rules.md)，下文保留构建号 3 的验证过程。

打开签名的 `VPN-Splitter-ExternalControl.app` 即进入新版主窗口。右侧可在「网站与 IP」和「应用」间切换。仅选择、保存或导出规则时可直接打开。准备验证直连时，先从已有客户端连接 VPN。首次需要管理直连目标时，按提示批准本机辅助服务。遇到恢复提示先核查，确认已无待恢复记录再继续。

`dev.sh provider-build --sign` 生成的 `VPN-Splitter.app` 会显示「WireGuard 联调」，用于验证受限 IPv4 隧道。Flow Probe 用于应用命中及实际出口实验。用户试用新版窗口从签名控制版进入。

如果已装过旧版，请先在旧版停止分流并核查恢复状态。旧服务已注册时，在确认清理后使用原应用设置注销，再退出旧版。整份替换应用，保留原规则文件。不要单独替换内嵌程序。系统提示拒绝时请保留提示，不降低系统安全设置。

1. 在右侧“网站与 IP”输入一个域名或 IPv4 地址，按回车添加。首次添加自动创建“日常使用”。已有方案会沿用原选择。批量添加入口在输入框右侧。
2. 用每条规则旁的开关选择直连或沿用原 VPN。右上角方案菜单可切换、复制、重命名或删除方案。未加入列表的输入须先添加或按 Esc 清除。
3. 点击左侧“开启分流”。如需授权，先按提示处理再继续。确认界面会显示本次实际 IPv4 目标、出口和已有的直连项。检查无误再点“确认开启”，过期后重新检查。系统检测只读取网络，不会自行开启或恢复分流。
4. 用新建的 IPv4 连接分别核对目标与未选目标的出口。点“关闭分流”后再核对恢复。左下方更多菜单可检查恢复记录和详细状态。原 VPN 仍由原客户端控制。

仅在获准测试且具备独立恢复方式的环境试用。仅支持有明确路径的 IPv4。Helper 试用每次最多 8 条 /24 至 /32 直连路由，总计不超过 2048 个地址。域名按解析出的 IPv4 执行，其他共享地址的网站也可能直连。已有域名后缀规则只解析填写的域名本身。不能把检测到路径、签名成功或规则读回当作真实流量验证。

## 导入、导出与连接

- “导入”可读取本机 TXT 或本应用导出的 JSON，文件上限 256 KiB。文本每行一个域名、IPv4 或网段，支持原有带类型行及以 # 开头的注释。整批检查后预览，确认后创建独立方案。原方案保留，导入不会开启分流。每套最多 64 条，本机最多 16 套。
- “导出”生成当前方案的版本化 JSON，保留顺序、类型、应用标识和启用状态。重新导入会创建新标识，不覆盖已有方案。文件含域名等隐私信息，请仅分享给可信任的人。
- “应用”可选取已签名的本机应用，新增项默认停用。现有启用的应用或关键字规则会阻止整套方案执行，可查看并显式停用。独立 Flow 实验仍可通过更多菜单使用。
- 左侧网络卡片可进入连接页，显式选择 WireGuard .conf、核对后保存网络结构。使用独立本机草稿，不保存原文件、私钥或预共享密钥，未连接 WireGuard。保留原始文件。移除草稿不影响原文件。
- 普通开发预览默认不自动检测，不可授权应用。签名控制版默认在启动、回到前台和网络变化时只读检测，可在设置关闭。快照 30 秒后过期，只保留上次形态提示。额外的连续监测仍需手动开启。

## 验证记录

在 macOS 27.2.1（26B131）、Apple Silicon、Swift 6.4.2 执行。证据仅包含合成数据和分类汇总。

| 验证 | 结果 | 范围 |
| --- | --- | --- |
| Swift Debug、Release | 各 464 项通过 | ExternalCore 98、ExternalExecution 77、ExternalControl 39、ExternalFlow 40、RouteAudit 8、AppCore 202。AppCore 用 Swift Testing 计数。两种构建均打开 warnings-as-errors |
| Python 离线合同 | 81 项通过 | external 27、external_helper 15、external_execution 26、external_flow 13。包括编辑期间旧预览失效、首次添加、同名导入、旧方案保留、确认窗口防重入 |
| 原生界面与文件 | 本机离屏检查通过 | 临时 SwiftUI 宿主使用真实视图与独立合成存储，检查 930×625 浅色空方案及规则列表、832×570 深色窗口。以合成 .conf 验证草稿添加、重新读取和移除，TXT 读取通过。未在正式安装窗口执行交互 |
| 自动检测 | 局部通过 | 真实只读采集显示已识别 VPN 路径。检查系统变化订阅可创建，合成 10 个连续触发只调用一次，撤销计划后无额外调用。未切换实际网络 |
| 构建 | 通过 | external-build 本机 ad-hoc 只读预览，external-helper-build 持续试用 Release。控制版和内嵌 Helper 的 Developer ID、时间戳、runtime、哈希、严格验签及服务 plist 已检查 |
| 系统与出口 | NOT RUN | 未替换已安装版本、未注册或启动真实 Helper、未执行路由写入和真实双出口。未验证按应用公网直连、WireGuard 隧道、睡眠切网、两小时资源、公证或发行 |

临时测试初次使用系统临时路径时，已有 WorkspaceLease 拒绝了标准化后经过符号链接的目录。改用用户目录下新建的独立测试目录完成验证，没有放宽存储检查。正式版使用用户 Application Support 下独立目录。

复测可在仓库根目录执行以下离线命令。

```sh
set -e
scratch=$(mktemp -d)
for mode in debug release; do
  for pkg in Packages/ExternalCore Packages/ExternalExecution Packages/ExternalControl Packages/AppCore Packages/ExternalFlow tools/external/RouteAudit; do
    swift test --package-path "$pkg" --scratch-path "$scratch/$(basename "$pkg")" -c "$mode" -Xswiftc -warnings-as-errors -j 4
  done
done
for suite in external external_helper external_execution external_flow; do
  python3 -B -m unittest discover -s "tests/$suite" -v
done
```

回退前先停止分流并核查恢复状态。新窗口复用原规则版本，独立连接草稿不影响旧客户端。不要删除已有方案、恢复记录或锁文件。

### 2026-12-18 试用交付修正

用户打开上次交付的 WireGuard 联调包，报告看不到新版窗口的应用选择。产品试用改用签名控制版。WireGuard 联调包的系统显示名、窗口及首页标注联调用途。原构建入口和数据位置继续用于各自的开发操作。

两份 Release 均在本机重新构建。控制版与内嵌 Helper 的 Developer ID、时间戳、严格验签及二进制哈希通过。WireGuard App 与扩展的 Apple Development 签名、描述文件及源码指纹通过。External 27 项及 Provider Runtime 9 项离线合同通过。安装、系统批准、实际出口和停止恢复为 NOT RUN。若要回退交付标识，可直接撤回此提交，规则和凭据无需迁移。
