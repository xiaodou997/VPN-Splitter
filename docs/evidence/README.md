# 技术验证证据

先看[当前能力与验收状态](../acceptance-status.md)。每份记录只覆盖所列版本、环境和操作。

- [EX-PERF-02 · 突发地址授权与 UDP 转发](ex-perf-02.md)
- [EX-PERF-01 · 地址判定、网页确认、规则行与连接释放](ex-perf-01.md)
- [1.4.0 签名、公证、本机升级与 GitHub Release](dist-01-v1.4.0.md)
- [1.4.0 源码的规则策略与窗口验证](ex-ui-11-rule-policy.md)
- [1.3.0 公开预览版与下载校验](dist-01-v1.3.0-prerelease.md)
- [1.3.0 的编译、公证和本机升级](ex-flow-22-app-language.md#130-签名版与本机升级)
- [签名版 VPN 应用分流样本](real-test-2026-12-26.md)与[手动清理残留](ex-int-20-clean-up-what-was-left.md)
- [WireGuard 引擎](wg-int-12-wireguard-product.md)与 [OpenVPN 回环协议](ov-int-01-openvpn-product.md)
- [单表规则](rule-order-02-one-table.md)、[网页域名与 IPv6](ex-flow-21-web-dual.md)

## 新增记录

每次验证复制 [template.md](template.md)，建议命名为 `S0-YYYYMMDD-short-name.md`。每份记录引用开发任务和 [测试 ID](../test-plan.md)，包含环境、步骤、预期与真实观察、恢复结果、结论和遗留问题。

直接执行的结果使用 PASS、FAIL、BLOCKED、NOT RUN、NOT APPLICABLE。用户反馈另标 USER_REPORTED，写清反馈覆盖的操作。NOT APPLICABLE 必须写理由；不能用于豁免发布必需能力。演示视频、路由表、源码可编译各自只能支持对应层面的结论，不能互相替代。

公开仓库只保存脱敏结果和合成配置。禁止上传有效 .conf/.ovpn、私钥、密码、令牌、认证回调、完整企业域列表、未脱敏日志或全量抓包。原始材料留在有授权的本地位置，以本地引用标识关联，不把私有路径或机密链接写入公共记录。

证明出口时尽量使用用户控制的服务端记录或限定范围的链路观察，并说明这种证据的局限。未测 IPv6、DNS、重连等必须逐项列出。

阶段关闭由实际执行者和维护者依据证据确认；模板中不得预填成功结论。
