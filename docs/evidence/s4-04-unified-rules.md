# S4-04 同一窗口选择连接方式和保存应用

2026-12-21 · 基线 `cd03dc0` · [整合计划 P0/P1](../product-integration-plan.md) · P-02/05/06、RULE-02/05～07、UX-01～05、WG-03/04、T-U02/03/04、T-P10、T-E10

## 试用构建号 4

本轮只推荐签名控制版 `VPN-Splitter-ExternalControl.app`。选择应用、编辑方案和检查 WireGuard 范围都不需要启动分流或批准系统服务。已有旧版正在管理分流时，先在原版本停止并核查恢复。涉及替换已注册服务时按[原有升级流程](ex-ui-01-consumer-window.md#给试用者)处理，保留完整应用和原数据。

1. 在「使用已有 VPN」的规则页选「应用 → 选择应用」，选择一个本机签名应用。检查名称、数量与「仅保存」状态。回到「网站与 IP」可管理原直连规则。
2. 点左下角「切换连接方式」，选 WireGuard 下的「导入配置」或已有草稿的「选择并配置」。使用本机合成的 `Offline-Demo.conf` 做离线检查。保存后仍在同一窗口，左侧显示配置名称和「WireGuard 草稿 · 未连接」。
3. 在「IPv4 目标」添加 `10.20.1.7`，点「检查分流范围」或按 ⇧⌘P，合成样本预期通过。再添加 `10.21.0.7`，合成样本预期整批拒绝。停用越界目标后可重新检查。范围检查只看已保存配置结构和当前方案中启用的 IPv4 目标。
4. 在 WireGuard 的「应用」中选择应用。切回已有 VPN，核对原规则和开关。再选 WireGuard，退出重开，核对上次选择和该配置的独立规则。修改尚未保存或有活动会话时，先完成编辑或核查停止结果。
5. 两种模式均可导入导出规则。JSON 按方向区分，导入方向不符时提示切换。TXT 没有方向标记，按所选模式展示导入预览，确认后新建方案。WireGuard 的 TXT 只接受 IPv4 地址和对齐网段、空行及注释。

**当前限制**　应用只保存显示名和签名标识，保持停用。此窗口不建立 WireGuard 隧道，不保存私钥，也不读取联调版凭据。合成配置仅供离线检查。实际第三方 VPN 直连仍须原客户端在线、认证 Helper 复核及本次明确确认。使用此功能前须有现场授权、隔离环境和独立恢复办法。

## 数据、失败与回退

- External 沿用原方案目录和版本。WireGuard 在 ConnectionDrafts 目录内为每份结构草稿保存独立的 `include-<UUID>.json`，格式为 `wireguard-include-drafts-v1`。配置名相同不能互用规则。偏好中仅新增最近选中的草稿 UUID。切回已有 VPN 时清除这一选择。
- 共享编辑器、选择器及带版本检查的原子存储。范围检查前复核磁盘方案与配置草稿。缺失、冲突、越界、启用应用、混入域名或网段未对齐均拒绝。移除有关联方案的草稿前须另行处理这些方案。规则文件与应用选择可能包含隐私信息，勿提交或公开分享。
- WireGuard 方案无法作为 Helper 的输入。切入草稿时暂停已有 VPN 的自动检测并停止只读监测。未增加网络写权限、扩展授权、共享 Keychain 或新依赖。旧版不认识新规则文件，用兼容的完整控制版回退并保留数据，不删锁、不改写工作区版本、不单换 Helper。

## 本批证据

| 事项 | 结果与范围 |
| --- | --- |
| Swift 离线 | Debug、Release 各 356 项通过，均启用 warnings-as-errors。ExternalCore 102、ExternalPreview 1、ExternalControl 39、ExternalExecution 77、ProviderConfiguration 137 |
| Python 合同 | 9 组 222 项通过，1 项仅 Linux 的环境测试跳过。S1 标题测试区分基础版和联调版，保留开发工具检查。Helper 替身验证 WireGuard 方案在通信前被拒绝 |
| 原生窗口 | 独立合成目录、临时偏好和 SwiftUI 离屏宿主。检查 930×625、832×570 的连接选择、空列表、目标列表、范围结果和深色显示，切换原生分段控件确认应用页显示仅保存。合成配置通过实际文件读取。未操作已安装的用户窗口 |
| 试用控制版 | Release 持续试用构建号 4 编译通过。App 和内嵌 Helper 的 Developer ID 签名、时间戳、严格验签、文件哈希与服务 plist 核对通过。未公证、安装、注册或开启分流 |
| P0.2 目录布局 | 锁定工具链的 provider-build 原生无签名编译链接通过，151 份 Swift 源码哈希复核一致。另编译默认无试写权限的 Helper。在临时目录以 Managed 联调宿主验证 LaunchServices、LaunchDaemons、SystemExtensions 共存，三个 arm64 组件分别 ad-hoc 签名、严格校验及整包校验通过。临时包未分发。此实验没有把两个运行后端接进产品界面 |
| 统一身份与真机 | NOT RUN。保留 [ADR-020](../adr/ADR-020-unified-product-host.md) 提案。新宿主的正式签名、旧调用方隔离、真实 Keychain、服务批准、扩展激活、握手、双出口、按应用公网直连、停止恢复及升级均待独立验证 |

离线复测命令如下。无需真实配置或系统授权。

```sh
set -e
for mode in debug release; do
  for pkg in ExternalCore ExternalControl ExternalExecution ProviderConfiguration; do
    swift test --package-path "Packages/$pkg" -c "$mode" -Xswiftc -warnings-as-errors
  done
done
for suite in external external_helper external_execution external_flow provider provider_runtime localdev s1 dev; do
  python3 -B -m unittest discover -s "tests/$suite" -v
done
```
