# EX-UI-09 · 1.5.2 主表调序

2027-01-01。拖放到另一行或通过菜单移位时调用现有规则编辑器，沿用清单保存、错误提示和撤销。搜索和批量管理期间不能移位。独立的「规则测试」保留预览与确认。未改变权限、网络策略或数据格式。

- `dev.sh external-test` 的 Debug 和 Release 均无失败。RuleInteractionTests 核对跨行移动、保存和撤销，规则测试仍需确认。Python 24 项通过。默认跳过的渲染测试用合成数据和 VPNSPLITTER_SCREENS_ONLY=29- 单独运行，Debug 通过，生成 14 张图。
- 默认 Go 1.27.5 不在锁定版本中。改用本机已有 Go 1.27.1，运行 `dev.sh external-flow-build --applications --wireguard --openvpn` 未签名编译通过。主程序和扩展均为 1.5.2（20270101.1319）。
- 未签名、公证或安装。真机拖放、菜单移位、重启后核对顺序和实际网络出口未验收。
