# RULE-SITE-01 · 1.7.0 网站分类

2027-01-01 · EX-DIAG-02、RULE-02/06、T-E02/03、T-U03。见[网站分类设计](../adr/ADR-RULE-SITE-01-website-groups.md)。

## 目录与复核

- V2Fly domain-list-community 固定提交见 [build-lock.json](../../third-party/geosite/build-lock.json)。用 `python3 tools/external/check_geosite.py <固定提交的本地仓库>` 核对上游许可、来源和数量。已通过 84 项，包含 82 个主域或子域后缀和两个完整主机名。网易云音乐仅取原有两个大域下的 music 子域。没有取用整个共享 CDN 域。MIT 许可随应用分发。
- 14 个国内服务组、它们的一个精选合集及 OpenAI 和 Google。每个分类一行，规则数量上限不变。一个条目不是一条 IP 路由。版本化 ID 用于清单，内容校验值用于应用与扩展核对。不自动更新。
- 分类放在清单前面会覆盖其范围内的后续例外。测试检查调序、导入导出、重启、未知分类拒绝，以及同 IP 多网站、精确共享主机、无名称和不同走法。目录的组成和合成规则判断不能证明真机可用。

## 离线与构建结果

- PolicyCore 使用 warnings-as-errors，Debug 与 Release 各 89 项通过。external-test、external-flow-test、external-execution-test 两种配置分别通过 213 项预览、126 项核心、20 项消息、132 项代理、7 项控制和 116 项执行测试，Python 各 24、26、28 项通过。使用合成规则渲染浅色和深色编辑器与首页。
- 使用本机锁定的 Go 1.27.1 运行 `dev.sh external-flow-build --applications --wireguard --openvpn` 未签名编译通过。主程序和扩展均为 1.7.0（20270101.1357）。应用包含 10 项许可，核对 V2Fly 内容与固定版本完全一致。未签名、公证、安装或激活。

## 现场验收 · NOT RUN

签名版在授权隔离环境用副本测试。对照「中国大陆」单独直连、加「哔哩哔哩」及加「中国大陆常用网站（精选）」三组。分别观察浏览器新建的 TCP 和 UDP 连接，区分系统提供名称、域名缺失、地区数据库判断、分流决定、真实接口和服务端出口。核对同一 CDN 的无关主机仍按原计划处理。再验证两个配置文件来源、双栈和旧扩展拒绝。停止后检查临时设置和原 VPN。未实施现场网络修改，不宣称解决卡顿。
