# S4-04 P2 统一运行候选的构建与离线验证

2026-12-21 · 起点 `2b77f8c` · [实施计划](../product-integration-plan.md) · [ADR-020 提案](../adr/ADR-020-unified-product-host.md) · WG-03～05、P-02/05/06、SEC-01～03、REL-01/02、T-W01/02/04/09、T-E10/11、T-U01～05/07

**内部集成候选，构建号 5。** P2.1 和 P2.2 已接线并完成下列离线验证。按用户选择，本轮不改系统，P2.3 现场测试为 NOT RUN。保留[构建号 4 的日常试用入口](s4-04-unified-rules.md)，无需切换安装或下载历史版本。

## 窗口与两个后端

- 集成构建将原 WireGuard 联调标签页替换为 P1 的同一个 SwiftUI 入口。主窗口按连接方式展示规则和操作。WireGuard 的「连接详情」显示所选配置、方案、当前 IPv4 目标、已发布版本与系统状态。启用扩展、读取已存配置、重新选择原始文件后保存、连接前检查、连接各有独立操作。关闭详情不启动或停止会话。
- 已保存的结构草稿不含密钥。正式材料要重新通过单对端、IPv4 数字端点、无 DNS 字段及 AllowedIPs 约束检查。草稿 UUID 和工作区 revision 与正式记录绑定。交付时核对结构和解码后的策略，启动请求前再核对磁盘草稿、规则、系统选择和网络。工作区改版后要重新保存。仅结构匹配无法证明原始密钥相同，授权保存前仍需核对所选文件。
- 第三方 VPN 保留原客户端连接、Helper 预检与二次确认。预检和实际应用前均核对 Managed 状态。WireGuard 启动前及提交前复核已有 Helper 是否空闲、是否有待恢复记录和当前物理路径。未注册的 Helper 不会因选择 WireGuard 被自动注册。遇到旧服务、未确认授权、其他活动 IPv4 隧道、冲突或不确定状态时停止。
- 运行连接的握手信号来自现有 Go 引擎，限当前单对端。Go 侧仅返回是否观察过有效握手的标志，原始配置和时间戳不经过该接口。状态查询限已消费运行授权的同一 XPC 连接。引擎启动、系统连接、曾经握手和目标实际出口分别判断。
- 正式运行提交前在本机偏好保存 IPv4 物理路径、路由和 DNS 服务器的摘要。停止后须在系统报告空闲时，间隔 500 ms 两次独立采样并与启动前比对。只排除 [ADR-EX-INT-11](../adr/ADR-EX-INT-11-cloned-neighbor-cache-epoch.md) 规定的邻居缓存行。重开仍有待核查标记时先处理恢复。差异可能由合法切网引起，此时仍会阻止新会话，不能据此删除路由或覆盖 DNS。摘要没有路由删除权，不涵盖完整 IPv6、所有 resolver 选择或系统崩溃的原子恢复。
- 两种连接方式目前都只保存应用选择。P3 按应用公网直连待独立验证。

## 构建和身份

使用项目锁定的 Go 1.27.1 和现有本机开发签名，依赖取自已校验缓存。开发构建命令仅编译和验签，不安装、不打开应用、不注册或激活服务。

```sh
/bin/bash dev.sh provider-build --unified --sign --route-trial
```

`--unified` 生成独立临时 Xcode 工程，保持 S1 基础工程、旧 provider-build 和控制版的原入口。`--route-trial` 仅在统一构建显式签名时允许，编入用户确认后才能使用的试用路径。省略该选项只核查打包和界面，省略签名的产物不可安装。两类候选使用不同的签名字段。正式 Developer ID 发行、公证和安装升级不在本轮范围内。

| 检查 | 结果 |
| --- | --- |
| 原生 Release | 同一 `VPN-Splitter.app` 包含单一主窗口、Packet Tunnel 系统扩展、内嵌 Helper 与 v2 LaunchDaemon plist。arm64 编译、链接、引擎符号、155 份 Swift 源码哈希及两个内嵌程序哈希核对通过 |
| 签名 | Apple Development，三个组件严格验签和 Hardened Runtime 通过。核对 App 与扩展的描述文件、实际 NE 权限、Team、App Group、Mach 服务、安装及沙箱权限。两份描述文件均未单列 App Group，实际签名的组均匹配同一 Team 前缀。此种命名的 macOS 规则见 [Apple 的 App Group 说明](https://developer.apple.com/documentation/xcode/accessing-app-group-containers) |
| 静态正反检查 | 3 个匹配组件符合签名要求。错误 Team、原 WireGuard 宿主、旧 Packet Tunnel、旧控制版、旧 Helper、初步集成包、新主程序面对旧服务要求、试用 App 与扩展分别面对仅核查要求共 9 个不匹配样本均被拒绝。仅涉及磁盘签名。没有运行真实服务的拒绝测试 |
| 编译警告 | 原生 Xcode 日志仍含 WireGuardKit 捕获方式、ManagedUnderlayMonitor 多余 try、旧 header map、AppIntents 元数据和已签名组件跳过 strip 的警告。单独 Swift 包回归开启 warnings-as-errors |

## 离线回归

- Swift Debug、Release 各 359 项通过。ExternalCore 102、ExternalPreview 3、ProviderConfiguration 138、ExternalControl 39、ExternalExecution 77。
- Python 合同共 342 项，339 通过，3 项仅适用 Linux 的负向用例跳过。包括应用与扩展工程生成、试用开关、Helper 拒绝另一活动会话、握手信号隔离、Go race 和 Swift/C/Go 替身通道。
- 使用独立合成存储和原生 SwiftUI 离屏宿主，检查浅色、深色、最小窗口、连接详情和应用标签。没有启动签名候选包。替身覆盖保存、交付检查、启动、重复启动、网络变化、停止、恢复摘要不一致及重开阻断。
- 首次桥接构建将握手用例放在单独编译队列的测试组，导致未定义符号。调整到完整桥接夹具后重新构建和复测通过，未修改锁定上游版本。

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

## 尚未执行与回退

P2.3 需要单独现场授权、隔离环境和独立恢复方式。未安装或替换应用，未申请 Helper 或扩展批准，未读写用户的 VPN 凭据，未做真实 XPC 接受与拒绝、握手、出口、睡醒切网或停机恢复测试。后续以同一构建分轮验证第三方 VPN 和 WireGuard，记录目标与对照的新连接出口。旧服务若已注册，先由旧版本停止、审计和注销。无法确认清理时保留记录，不混装组件或强行接管。源码回退使用后继提交，保留本地配置、Keychain、锁和历史证据。
