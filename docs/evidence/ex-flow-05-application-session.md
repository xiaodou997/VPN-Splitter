# EX-FLOW-05 · 主窗口按应用直连

2026-12-21 · S4-04 P3 · 起点 `ec16e97` · RULE-06/07、EX-01～08、T-E09、T-U03/05

[用户确认的优先顺序](../product-integration-plan.md)将第三方 VPN 的按应用直连提前。[ADR-EX-FLOW-05](../adr/ADR-EX-FLOW-05-application-session.md)允许主程序开发先行。**日常入口仍为构建号 6，应用仅保存。** 开发机已安装该版本，安装后严格验签及两个可执行文件哈希核对通过。此次没有替换它，也没有启动任何签名 App。

## 代码范围

- [共享窗口](../../Packages/ExternalCore/Sources/ExternalPreview/ExternalNavigationView.swift)在具备扩展的内部签名目标中提供应用开关。已有 VPN → 应用 → 选择应用 → 勾选要直连的应用 → 核对应用。权限和开启分别确认。停用的应用不参与，只要混入已启用的地址或关键字就拒绝整套方案。建议使用独立方案，避免影响已保存的地址选择。WireGuard 草稿规则始终保持独立和停用。
- [会话控制](../../Packages/ExternalCore/Sources/ExternalPreview/ApplicationSplit.swift)核对规则修订、本机应用身份和 VPN 路径。[系统接口](../../integrations/external-flow/NativeApplicationProxy.swift)只打包在专用目标中。该目标沿用现有 Flow 宿主的签名和扩展标识，不含 Helper 或 Packet Tunnel。已有代理配置、运行中的另一客户端、路由恢复记录存在或不可读均阻止开启。权限不足无法判定时也拒绝，不擅自清理。新会话不再使用探针规则桥。
- [有界协议](../../Packages/ExternalFlowWire/Sources/ExternalFlowWire/ApplicationFlow.swift)把应用标识和本次代码指纹留在内存通道。扩展只接受本会话首份清单，后续消息只能按序续期。主程序每轮复查方案和网络，间隔约两秒。扩展首次等待上限 15 秒，续期有效期 10 秒。关闭窗口保留会话。关闭分流、退出请求、睡眠和检查失败会触发停止。配置移除前重新核对代次，移除后复读。清理失败保留恢复标记，重开后由用户显式核查。不会卸载整个系统扩展。
- [转发实现](../../Packages/ExternalFlow/Sources/ExternalFlowProvider/ExternalFlowRelayEngine.swift)只为本次确认且与来源代码身份一致的应用转发新 IPv4 TCP/UDP 连接。核对来源签名标识和构建标识，必要时尝试用系统审计令牌核对代码身份。无法确认、单独签名的子进程、未选中应用沿用系统路径。覆盖首字节 1～126、128～223 的 IPv4 地址，排除目的端口 53。保留现有 DNS 规则。选中的连接通过已核对的物理接口转发，受厂商强制保护限制。未增加按目标写路由的替代方式。
- 已加载规则、命中数、开始转发、失败或拒绝、身份未确认和真实公网出口各有不同含义。显示前几项无法推断公网出口。此前独立探针的 [TCP](ex-flow-02-realmachine.md) 和 [UDP](ex-flow-03-udp-relay-realmachine.md) 局域网样本不能作为本次通过依据。

## 构建与检查

| 项目 | 结果 |
| --- | --- |
| 内部构建 | `20261221.1305`，共享 SwiftUI 主程序和透明代理系统扩展，arm64，两者均使用 Developer ID Application，严格验签、时间戳、Hardened Runtime、团队、描述文件与权限匹配通过 |
| 离线回归 | Swift Debug、Release 均启用 warnings-as-errors，各 172 项通过。ExternalCore 102、ExternalPreview 13、ExternalFlow 48、ExternalFlowWire 9。Python 六组共 114 项通过 |
| 覆盖 | 同目的地应用选择与对照、无签名来源、独立子进程、混合规则拒绝、同名重复、版本改变、IPv4 前缀覆盖、授权与二次确认、重复启动、启动中取消、过期与乱序、变网、错误回执、恢复重开和异主拒绝。系统接口使用替身 |
| 窗口检查 | 在独立目录和偏好域使用合成应用及会话替身离屏加载 SwiftUI。检查 980 × 660 列表及开启确认、832 × 570 授权和深色运行状态。未使用真实扩展或出口 |
| 系统与发布 | NOT RUN。此候选未公证、安装、申请授权、激活扩展、写入系统代理配置或测试真实流量。开发机原 VPN、Helper、路由和 DNS 未改动 |

首次构建遇到 Swift 6 系统扩展委托隔离诊断，已沿用主队列委托做法并重建。一次测试断言把相等比较左右写反，修正后整组重跑。Xcode 仍有旧式头文件映射、AppIntents 元数据和跳过已签名扩展 strip 的提示。

```sh
set -e
for package in ExternalCore ExternalFlow ExternalFlowWire; do
  for mode in debug release; do
    swift test --package-path "Packages/$package" -c "$mode" -Xswiftc -warnings-as-errors
  done
done
for suite in external external_flow external_helper external_execution provider_runtime dev; do
  python3 -B -m unittest discover -s "tests/$suite" -v
done
/bin/bash dev.sh external-flow-build --applications
/bin/bash dev.sh external-flow-build --applications --sign \
  --identity "$IDENTITY" --team-id "$TEAM_ID" \
  --app-profile "$FLOW_APP_PROFILE" --extension-profile "$FLOW_EXTENSION_PROFILE"
```

无签名模式标记为 ReviewV1，不开放启动。仅签名构建标记 TrialV1。构建入口不安装、不激活。不要同时使用诊断探针和应用直连构建。回退须由发起版本先结束会话、核查配置并退出，保留规则、原凭据与恢复记录，使用完整匹配的旧版本。

## 待确认

按 P3 在获得现场授权且具备隔离环境和独立恢复方式后，核对系统批准、真实应用身份、同目的地址与端口下两应用的 TCP/UDP 公网出口和停止恢复，再覆盖切网、崩溃与睡醒。产品正式身份及与地址分流的升级互斥仍待整合。当前不承诺所有应用子进程、厂商或全地址族兼容，不要求用户关闭原 VPN 保护。
