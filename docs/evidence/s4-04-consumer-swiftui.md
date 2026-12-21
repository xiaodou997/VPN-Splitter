# S4-04 P2.5 · 面向普通用户的原生窗口

2026-12-21 · 源码基线 `6e02fe2` · UX-01～06、P-02/05/06、RULE-02/06/07、WG-03～05、T-U01～05/09、T-E10、T-W02/09

## 本轮交付

| 范围 | 结果 |
| --- | --- |
| 设计目标 | 用户已确认[交互设计稿](../design/consumer/README.md)。从一个窗口完成连接选择、规则编辑、核对和停止 |
| 原生代码 | [共享 SwiftUI 入口](../../Packages/ExternalCore/Sources/ExternalPreview/ExternalPreviewApp.swift)及两个打包入口。没有嵌入网页或场景切换器。沿用同一数据格式、签名身份和授权边界 |
| 试用构建 | `VPN-Splitter-ExternalControl.app` 构建号 **6**，arm64 Release，Developer ID Application。应用和内嵌辅助服务的严格验签、身份、时间戳、Hardened Runtime 与文件哈希均通过 |
| 内部集成构建 | `VPN-Splitter.app` 构建号 7，arm64 Release，Apple Development。主程序、系统扩展、辅助服务验签通过。仅供 P2.3 集成验证 |
| 安装与真机 | **NOT RUN**。没有安装、替换、启动以上两个签名包，没有申请系统权限、管理真实 VPN 凭据、连接隧道或更改网络。P2.3、按应用分流、真实出口、恢复及普通用户测试均未验收 |

**只使用构建号 6 作为日常试用入口。** 两个构建使用相同的界面源码。控制版可以为已有 VPN 管理有限的 IPv4 直连规则。WireGuard 可保存配置结构、规则并检查地址范围，当前不提供连接。内部版编入 WireGuard 连接引导，仍需单独现场授权、隔离测试环境和独立恢复方式。旧版管理过分流时，先由原版停止和核查。需要更换已注册服务时遵循[原升级约定](ex-ui-01-consumer-window.md#给试用者)，不混装组件。

## 体验路径

1. 首次进入时选择已有 VPN 应用或 WireGuard 文件。已载入规则方案、恢复了上次所选 WireGuard 连接或有待恢复状态时，不强制重新引导。左下角的连接卡片用于切换。两种方式继续各自保存方案。
2. 有原 VPN 时，「网站与 IP → 添加规则」选择希望直接连接的目标。其余流量沿用原 VPN。右上角方案菜单用于新建、重命名、复制、删除，旁边的「…」提供批量添加和文件交换。开启前仍须批准辅助服务并确认本次地址。域名按解析出的 IPv4 执行，共享地址可能一起直连。后缀仅处理填写的域名。
3. WireGuard 选择本机 .conf 文件后，先检查配置结构。单个服务器、数字 IPv4 地址、无 DNS 覆盖等限制与后续检查保持一致。导入成功只保存结构。添加、编辑、启用 IP 和导入规则时检查范围。以合成样本的 `10.20.0.0/16` 为例，`10.20.1.7` 可加入，`10.21.0.7` 在保存前提示越界。正式提交仍需核对完整规则和当前配置。
4. 在「应用 → 选择应用」中搜索并多选。按签名标识去重，同名时辅助显示身份。提交按整批校验，不存应用路径。**应用目前仅保存，不会改变流量。** 有不支持的启用项时，整套方案阻断，需显式停用后重试。
5. 「设置」包括通用、VPN 连接、分流规则、网络与安全和关于。外观可选浅色、深色或跟随系统。日常窗口不展示 Flow 实验或通信探针。调试构建保留内部工具。帮助与恢复可核对网络更改或导出仅含固定分类的摘要。详细网络信息需单独展开，不进入导出文件。
6. 关闭主窗口保留会话，可从菜单栏重开或请求停止。退出提醒可以关闭，未保存内容和清理未确认的保护仍保留。停止和关闭窗口分开处理。遇到未确认的恢复状态优先核查，不强删路由或回写旧 DNS。

## 验证方法与限制

- 使用隔离目录、独立偏好域和合成配置在 AppKit 离屏宿主加载实际 SwiftUI 视图。检查首次引导、浅深色、980 × 660 和 832 × 570、连接切换、WireGuard 空方案及范围、应用页、帮助、诊断、恢复、权限说明、五个设置分区与内部连接起始页。宿主未嵌入辅助服务，因此已有 VPN 主按钮显示「预览规则」。这项检查没有触发系统授权或流量。
- Swift Debug、Release 均以 warnings-as-errors 通过，各 **364** 项。ExternalCore 102、ExternalPreview 8、ProviderConfiguration 138、ExternalControl 39、ExternalExecution 77。[新增 5 项](../../Packages/ExternalCore/Tests/ExternalPreviewTests/ConsumerExperienceTests.swift)覆盖多选与重绑、容量与重复拒绝、待恢复优先级、配置和地址范围、外观与引导偏好。
- Python 离线合同 342 项，339 通过，3 项仅适用于 Linux 的负向检查跳过。窗口测试不等同于真实 Finder 启动、窗口关闭与重开、菜单栏、辅助功能、实际应用扫描及交互验收。
- 内部构建清单核对 158 份 Swift 文件和两个内嵌程序的哈希。控制版和内部版共 5 个正向签名身份检查及 11 个负向检查符合预期。反例包括错误团队、旧版与当前控制版冒用内部身份、旧联调宿主及其扩展、试用与仅审查标记混用。只涉及磁盘签名，不证明运行态通信已通过。
- Xcode 联合编译仍报告上游 WireGuardAdapter 捕获方式、ManagedUnderlayMonitor 多余 try、旧式头文件映射、AppIntents 元数据及已签名程序跳过 strip 的既有警告。尚未公证、发布或开展普通用户计时。

```sh
set -e
for mode in debug release; do
  for pkg in ExternalCore ProviderConfiguration ExternalControl ExternalExecution; do
    swift test --package-path "Packages/$pkg" -c "$mode" -Xswiftc -warnings-as-errors
  done
done
for suite in external external_helper external_execution external_flow provider provider_runtime packet_flow wireguard localdev s1 dev; do
  python3 -B -m unittest discover -s "tests/$suite" -v
done
```

在具备本机签名材料和锁定工具链的环境中沿用原构建命令。两条命令只构建与验签。

```sh
/bin/bash dev.sh external-helper-build --identity "$IDENTITY" --team-id "$TEAM_ID" --route-trial --sustained
/bin/bash dev.sh provider-build --unified --sign --route-trial
```

回退使用后续提交和匹配的完整应用。保留原有方案、草稿、锁、凭据、偏好及恢复记录。没有新增第三方依赖、权限声明、服务名或数据迁移。
