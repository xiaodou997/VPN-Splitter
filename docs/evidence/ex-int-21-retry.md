# EX-INT-21 · 异常关闭后的自动恢复

2027-01-01，macOS arm64。基于 main 的 c149c51。

- **文档目标**见 [ADR-EX-INT-21](../adr/ADR-EX-INT-21-retry.md)。只恢复 VPN 应用分流，保留原 VPN 和手动清理。
- **源码**在 SplitSwitch 等待两部分停止并限制重试次数，SplitProduct 在启动时消费上次成功运行的标记。标记存放在已有偏好域，卸载沿用 SplitData 的整域删除。沿用现有后台服务和系统授权。
- **离线验证**覆盖代理残留、仅路由残留、自动重开、清理期间取消、再次失败停止、主动退出、登录恢复和通知。测试使用独立临时偏好与模拟端口。初次取消用例中，两个模拟进程共享偏好却各保留一个代理，已改为把代理归属移交给新进程。
- **编译通过**。使用本机缓存的 Go 1.27.1 和 `/bin/bash dev.sh external-flow-build --applications --wireguard --openvpn`。核对生成工程 Sources 阶段的 65 个输入及 ExternalPreview 全部 Swift 文件。未签名主程序和扩展均为 1.5.0（20261231.1749），已安装的两者均为 1.4.0（20261230.0942）。保留上游 WireGuardKit 捕获、旧 headermap 和 App Intents 提示。
- **签名安装和真机验收 NOT RUN**。未安装、激活或改动网络。待授权隔离环境验证异常退出重开、服务拒绝时保留记录、主动关闭不重开，以及恢复后命中与未命中的实际出口。

最终分步复跑通过。ExternalCore 的 Swift Debug 和 Release 均启用 warnings-as-errors，每组 332 项中 331 项通过，未提供截图目录的 ScreenTests 跳过。tests/external 合同测试曾因并发等待 SwiftPM 锁超时，单独重跑 24 项全部通过。
