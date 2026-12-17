# ADR-WG-INT-11 在导入后检查 WireGuard 分流范围

2026-12-17 · Accepted · WG-03/04/05、S1-04、T-W02/03、T-P10、T-U04

External 控制窗口已有独立的 WireGuard 无密钥配置结构草稿。仅靠导入成功无法判断目标是否会被正式运行路径接受。仅让界面目标复用仓库内 ProviderConfiguration 的结构与策略检查，在导入后或对已保存草稿输入希望走 WireGuard 的 IPv4 地址和网段，返回汇总计数和失败原因。该功能不访问运行时工作区、凭据、原始配置或系统网络。普通直连规则方向相反，不自动转换或复用。

复用正式材料检查中的单 Peer、IPv4 数字端点、接口、DNS、AllowedIPs、保留段与基础设施约束。空、错误、超限和会扩大范围的输入整批拒绝。草稿只能生成计数，不能生成运行票据、CheckedManagedWireGuardInput 或可安装计划。正式保存、交付和启动仍重新读取并解析原始材料、检查认证、配置和真实网络。原 Helper 与 ExternalCore 纯逻辑目标不引入 ProviderConfiguration，不新增 entitlement、网络写入或新常驻服务。

用同一组合成配置与规则对照草稿检查和正式材料检查。实际隧道须单独签名验证，不能把预检结果当成握手或出口证据。撤回此界面不改变已保存的草稿、凭据或用户规则。
